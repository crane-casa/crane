//! What a client is told of a request's headers, and what the server gets of a request that its client held and let go with
//! headers of its own (GitHub #1303, #1304). Playwright's `route.continue({ headers: { ...route.request().headers(), more } })`
//! is how its users add one. Each line was asked of Chrome 160: wpt-results/lanes/cmds1/evidence/playwright/toldheaders-chrome160.txt,
//! continuerules-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const eql = std.ascii.eqlIgnoreCase;

const cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: *\r\n";
const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title>", "Set-Cookie: a=b\r\n" },
    .{ "/echo", events.echo, cors },
    .{ "/moved", "", "Location: /echo\r\nSet-Cookie: late=1\r\n" },
};

/// The client hints, which every request of a page has.
const agent = "sec-ch-ua sec-ch-ua-mobile sec-ch-ua-platform";

const Header = struct { name: []const u8, value: []const u8 };

/// A tab at `/p` over the site, whose client holds what goes to `/echo` and `/moved`.
const Client = struct {
    fx: events.Fixture = .{},
    tab: Tab = undefined,
    /// The other origin of the site.
    other: []const u8 = "",
    /// The log's length as the last request began.
    from: usize = 0,

    fn start(self: *Client) !void {
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.tab = .first(&self.fx);
        self.other = try self.tab.format("http://localhost:{d}", .{self.fx.site.listener.port()});
        _ = try self.tab.ok("Network.enable", .{});
        try self.tab.go("/p");
        try self.hold();
    }

    fn hold(self: *Client) !void {
        _ = try self.tab.ok("Fetch.enable", .{ .patterns = @as([]const struct { urlPattern: []const u8 }, &.{ .{ .urlPattern = "*/echo" }, .{ .urlPattern = "*/moved" } }) });
    }

    fn stop(self: *Client) void {
        self.fx.stop();
    }

    /// The next request that is held.
    fn held(self: *Client) !Held {
        const at = try self.fx.rec.awaitEvent("Fetch.requestPaused", self.tab.session, self.from, &.{});
        self.from = at + 1;
        const paused = cdp.at(self.fx.rec.at(at), "params").?;
        return .{ .tab = self.tab, .id = cdp.stringAt(paused, "requestId").?, .headers = cdp.at(paused, "request.headers").? };
    }

    /// What `expression`, a request's answer, comes to when nobody holds the request.
    fn plain(self: *Client, expression: []const u8) ![]const u8 {
        _ = try self.tab.ok("Fetch.disable", .{});
        const head = try self.tab.says(expression);
        try self.hold();
        return head;
    }
};

/// A request that waits for its client.
const Held = struct {
    tab: Tab,
    id: []const u8,
    headers: std.json.Value,

    /// The headers that the client was told, but `without`, and then `more`.
    fn told(self: Held, without: []const []const u8, more: []const Header) ![]const Header {
        const arena = self.tab.fx.arena_state.allocator();
        var list: std.ArrayList(Header) = .empty;
        var it = self.headers.object.iterator();
        next: while (it.next()) |header| {
            for (without) |name| if (eql(name, header.key_ptr.*)) continue :next;
            try list.append(arena, .{ .name = header.key_ptr.*, .value = header.value_ptr.string });
        }
        try list.appendSlice(arena, more);
        return list.items;
    }

    fn letGo(self: Held, headers: ?[]const Header) !void {
        _ = try self.tab.ok("Fetch.continueRequest", .{ .requestId = self.id, .headers = headers });
    }
};

/// The names of a told list, in small letters, one after the other.
fn names(arena: std.mem.Allocator, headers: std.json.Value) ![]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    for (headers.object.keys()) |name| try list.append(arena, try std.ascii.allocLowerString(arena, name));
    return joined(arena, list.items, " ");
}

/// The header lines of `head`, a request as the server got it, but those named in `without`, and `more`.
fn lines(arena: std.mem.Allocator, head: []const u8, without: []const u8, more: []const []const u8) ![]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, head, "\r\n");
    _ = it.next();
    next: while (it.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.NoHeaderLine;
        var left_out = std.mem.tokenizeScalar(u8, without, ' ');
        while (left_out.next()) |name| if (eql(name, line[0..colon])) continue :next;
        try list.append(arena, try std.mem.concat(arena, u8, &.{ try std.ascii.allocLowerString(arena, line[0..colon]), line[colon..] }));
    }
    try list.appendSlice(arena, more);
    return joined(arena, list.items, "\n");
}

fn joined(arena: std.mem.Allocator, list: [][]const u8, between: []const u8) ![]const u8 {
    std.mem.sort([]const u8, list, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return std.mem.join(arena, between, list);
}

/// A request to `url` whose answer is its own head.
fn fetchOf(tab: Tab, url: []const u8, options: []const u8) ![]const u8 {
    return tab.format("fetch('{s}', {{ {s} }}).then(r => r.text())", .{ url, options });
}

test "a client is told a request's user agent and referrer, and of one that it holds the cookies and the origin too" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const arena = c.fx.arena_state.allocator();
    const form = "document.body.innerHTML = '<form method=post action=/echo><input name=q value=1></form>'; document.forms[0].submit()";
    const cases = [_]struct { []const u8, []const u8, []const u8, []const u8 }{
        // Its script, whether it goes to the other origin; what the client is told as it begins, and as it is held.
        .{ "fetch('%/echo')", "", "referer " ++ agent ++ " user-agent", "accept cookie referer " ++ agent ++ " user-agent" },
        .{ "fetch('%/echo')", "o", "referer " ++ agent ++ " user-agent", "accept origin referer " ++ agent ++ " user-agent" },
        .{ "fetch('%/echo', { method: 'POST', body: 'x' })", "", "content-type referer " ++ agent ++ " user-agent", "accept content-type cookie origin referer " ++ agent ++ " user-agent" },
        .{ "fetch('%/echo', { method: 'POST', body: 'x' })", "o", "content-type referer " ++ agent ++ " user-agent", "accept content-type origin referer " ++ agent ++ " user-agent" },
        .{ "fetch('%/echo', { headers: { accept: 'text/mine', 'accept-language': 'xx' } })", "", "accept accept-language referer " ++ agent ++ " user-agent", "accept accept-language cookie referer " ++ agent ++ " user-agent" },
        .{ "(x => { x.open('GET', '%/echo'); x.send(); })(new XMLHttpRequest)", "", "referer " ++ agent ++ " user-agent", "accept cookie referer " ++ agent ++ " user-agent" },
        .{ "document.body.append(Object.assign(new Image, { src: '%/echo' }))", "", "referer " ++ agent ++ " user-agent", "accept cookie referer " ++ agent ++ " user-agent" },
        .{ "document.body.append(Object.assign(document.createElement('script'), { src: '%/echo' }))", "o", "referer " ++ agent ++ " user-agent", "accept referer " ++ agent ++ " user-agent" },
        .{ "document.body.append(Object.assign(document.createElement('script'), { crossOrigin: 'anonymous', src: '%/echo' }))", "o", "origin referer " ++ agent ++ " user-agent", "accept origin referer " ++ agent ++ " user-agent" },
        .{ "location.href = '%/echo'", "", "referer " ++ agent ++ " upgrade-insecure-requests user-agent", "accept cookie referer " ++ agent ++ " upgrade-insecure-requests user-agent" },
        .{ form, "", "content-type origin referer " ++ agent ++ " upgrade-insecure-requests user-agent", "accept content-type cookie origin referer " ++ agent ++ " upgrade-insecure-requests user-agent" },
    };
    for (cases) |case| {
        const origin = if (case[1].len > 0) c.other else c.fx.origin;
        errdefer std.debug.print("{s} ({s})\n", .{ case[0], origin });
        const text = try std.mem.replaceOwned(u8, arena, case[0], "%", origin);
        const url = try c.tab.format("{s}/echo", .{origin});
        c.from = c.fx.rec.log.items.len;
        const from = c.from;
        try c.tab.run(try c.tab.format("void ({s})", .{text}));
        const held = try c.held();
        const begun = try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.request.url", .equals = url }});
        const told = cdp.at(c.fx.rec.at(begun), "params.request.headers").?;
        try testing.expectEqualStrings(try joinedNames(arena, case[2]), try names(arena, told));
        try testing.expectEqualStrings(try joinedNames(arena, case[3]), try names(arena, held.headers));
        const page = try c.tab.format("{s}/{s}", .{ c.fx.origin, if (case[1].len > 0) "" else "p" });
        if (told.object.get("Referer")) |referrer| try testing.expectEqualStrings(page, referrer.string) else return error.NoReferrer;
        // Those that have the page's document go on; a document is let go and the page shown again.
        try held.letGo(null);
        if (std.mem.indexOf(u8, case[3], "upgrade") != null) try c.tab.go("/p");
    }
}

/// `text`'s names in the order that `names` gives.
fn joinedNames(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    while (it.next()) |name| try list.append(arena, name);
    return joined(arena, list.items, " ");
}

test "a request that its client lets go with the headers it was told and one more has the network's too" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const arena = c.fx.arena_state.allocator();
    const more = [_]Header{.{ .name = "x-mine", .value = "1" }};
    const cases = [_][]const u8{
        try fetchOf(c.tab, "/echo", ""),
        try fetchOf(c.tab, "/echo", "method: 'POST', body: 'x'"),
        try fetchOf(c.tab, try c.tab.format("{s}/echo", .{c.other}), ""),
        try fetchOf(c.tab, try c.tab.format("{s}/echo", .{c.other}), "method: 'POST', body: 'x'"),
        try fetchOf(c.tab, "/echo", "cache: 'no-store'"),
        // Its page waits for it.
        "(x => { x.open('POST', '/echo', false); x.send('x'); return x.responseText; })(new XMLHttpRequest)",
    };
    for (cases) |expression| {
        errdefer std.debug.print("{s}\n", .{expression});
        const plain = try c.plain(expression);
        c.from = c.fx.rec.log.items.len;
        const asked = try c.tab.begin(expression);
        const held = try c.held();
        try held.letGo(try held.told(&.{}, &more));
        try testing.expectEqualStrings(try lines(arena, plain, "", &.{"x-mine: 1"}), try lines(arena, try c.tab.end(asked), "", &.{}));
    }
    // A document's, by the client's navigation.
    const url = try c.tab.format("{s}/echo", .{c.fx.origin});
    _ = try c.tab.ok("Fetch.disable", .{});
    try c.tab.go("/echo");
    const plain = try c.tab.says("document.body.textContent");
    try c.hold();
    c.from = c.fx.rec.log.items.len;
    _ = try c.fx.rec.send("Page.navigate", try c.tab.format("{{\"url\":\"{s}\"}}", .{url}), c.tab.session);
    const held = try c.held();
    try held.letGo(try held.told(&.{}, &more));
    _ = try c.fx.rec.awaitEvent("Page.loadEventFired", c.tab.session, c.from, &.{});
    try testing.expectEqualStrings(try lines(arena, plain, "", &.{"x-mine: 1"}), try lines(arena, try c.tab.says("document.body.textContent"), "", &.{}));
}

test "a header that the client was told and leaves out is not sent; one that the network adds is" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const arena = c.fx.arena_state.allocator();
    // Those of the page's own request; its cookies, its referrer and its user agent are the network's to add.
    const theirs = "accept content-type origin " ++ agent;
    for ([_][]const u8{ "/echo", try c.tab.format("{s}/echo", .{c.other}) }) |url| {
        const expression = try fetchOf(c.tab, url, "method: 'POST', body: 'x'");
        const plain = try c.plain(expression);
        for ([_][]const Header{ &.{}, &.{.{ .name = "x-mine", .value = "1" }} }) |headers| {
            c.from = c.fx.rec.log.items.len;
            const asked = try c.tab.begin(expression);
            try (try c.held()).letGo(headers);
            const more: []const []const u8 = if (headers.len > 0) &.{"x-mine: 1"} else &.{};
            try testing.expectEqualStrings(try lines(arena, plain, theirs, more), try lines(arena, try c.tab.end(asked), "", &.{}));
        }
    }
}

test "a header that the client gives is sent in place of the network's own" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const arena = c.fx.arena_state.allocator();
    const expression = try fetchOf(c.tab, "/echo", "method: 'POST', body: 'x'");
    const cases = [_]struct { Header, []const u8 }{
        .{ .{ .name = "Cookie", .value = "mine=1" }, "mine=1" },
        .{ .{ .name = "origin", .value = "http://mine.test" }, "http://mine.test" },
        .{ .{ .name = "User-Agent", .value = "mine" }, "mine" },
        .{ .{ .name = "referer", .value = "http://mine.test/" }, "http://mine.test/" },
        .{ .{ .name = "Accept-Encoding", .value = "mine" }, "mine" },
        .{ .{ .name = "Accept-Language", .value = "mine" }, "mine" },
        .{ .{ .name = "Sec-Fetch-Mode", .value = "mine" }, "mine" },
        .{ .{ .name = "Accept", .value = "mine" }, "mine" },
        .{ .{ .name = "Cache-Control", .value = "mine" }, "mine" },
        // What the server trusts to tell where the request comes from stays true.
        .{ .{ .name = "Sec-Fetch-Site", .value = "mine" }, "same-origin" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0].name});
        c.from = c.fx.rec.log.items.len;
        const asked = try c.tab.begin(expression);
        const held = try c.held();
        try held.letGo(try held.told(&.{case[0].name}, &.{case[0]}));
        const head = try c.tab.end(asked);
        try testing.expectEqualStrings(case[1], events.header(head, case[0].name) orelse return error.NotSent);
        const without = try lines(arena, head, case[0].name, &.{});
        try testing.expectEqual(1, std.mem.count(u8, try lines(arena, head, "", &.{}), "\n") - std.mem.count(u8, without, "\n"));
    }
}

test "a client may not say how the message is sent" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const asked = try c.tab.begin(try fetchOf(c.tab, "/echo", "method: 'POST', body: 'x'"));
    const held = try c.held();
    for ([_][]const u8{ "Host", "Content-Length", "Connection", "transfer-encoding", "TE", "Upgrade", "Keep-Alive", "Trailer", "Proxy-Mine", "Set-Cookie" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        const headers = try held.told(&.{}, &.{.{ .name = name, .value = "7" }});
        try c.tab.refused("Fetch.continueRequest", .{ .requestId = held.id, .headers = headers }, -32602, try c.tab.format("Unsafe header: {s}", .{name}));
    }
    // It waits still.
    try held.letGo(try held.told(&.{}, &.{.{ .name = "Connection", .value = "keep-alive" }}));
    try testing.expectEqualStrings("1", events.header(try c.tab.end(asked), "content-length").?);
}

test "the cookies of a held request are those that the browser has as it goes on, and its headers are no redirect's" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    const Cookie = struct { name: []const u8, value: []const u8, url: []const u8 };
    const expression = try fetchOf(c.tab, "/echo", "");
    for ([_][]const u8{ "told", "changed" }, 0..) |value, i| {
        c.from = c.fx.rec.log.items.len;
        const asked = try c.tab.begin(expression);
        const held = try c.held();
        _ = try Tab.browser(&c.fx).ok("Storage.setCookies", .{ .cookies = @as([]const Cookie, &.{.{ .name = "a", .value = value, .url = c.fx.origin }}) });
        // Playwright leaves the cookies that it was told out of its list; a client without headers says nothing of them.
        try held.letGo(if (i == 0) try held.told(&.{"Cookie"}, &.{}) else null);
        try testing.expectEqualStrings(try c.tab.format("a={s}", .{value}), events.header(try c.tab.end(asked), "cookie") orelse return error.NoCookie);
    }
    c.from = c.fx.rec.log.items.len;
    const asked = try c.tab.begin(try fetchOf(c.tab, "/moved", ""));
    const first = try c.held();
    try first.letGo(try first.told(&.{"Cookie"}, &.{ .{ .name = "Cookie", .value = "mine=1" }, .{ .name = "x-mine", .value = "1" } }));
    try (try c.held()).letGo(null);
    const head = try c.tab.end(asked);
    try testing.expectEqualStrings("a=changed; late=1", events.header(head, "cookie") orelse return error.NoCookie);
    try testing.expectEqual(null, events.header(head, "x-mine"));
}
