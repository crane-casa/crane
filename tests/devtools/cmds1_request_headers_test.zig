//! What a client is told of a request's headers, and what the server gets of a request that its client held and let go with
//! headers of its own (GitHub #1303, #1304). Playwright's `route.continue({ headers: { ...route.request().headers(), more } })`
//! is how its users add one. Each line was asked of Chrome 160: wpt-results/lanes/cmds1/evidence/playwright/toldheaders-chrome160.txt,
//! continuerules-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const held_requests = @import("cmds1_held.zig");
const Header = held_requests.Header;
const eql = std.ascii.eqlIgnoreCase;

const cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: *\r\n";
const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title>", "Set-Cookie: a=b\r\n" },
    .{ "/echo", events.echo, cors },
    .{ "/moved", "", "Location: /echo\r\nSet-Cookie: late=1\r\n" },
};

/// The client hints, which every request of a page has.
const agent = "sec-ch-ua sec-ch-ua-mobile sec-ch-ua-platform";

/// A tab over the site, whose client holds what goes to `/echo` and `/moved`.
const client: held_requests.Client = .{ .pages = &pages, .holds = &.{ .{ .urlPattern = "*/echo" }, .{ .urlPattern = "*/moved" } } };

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
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const arena = c.arena();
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
            const url = try c.tab.format("{s}/echo", .{origin});
            c.from = c.fx.rec.log.items.len;
            const from = c.from;
            try c.tab.run(try std.mem.replaceOwned(u8, arena, case[0], "%", origin));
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
}

/// `text`'s names in the order that `names` gives.
fn joinedNames(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    while (it.next()) |name| try list.append(arena, name);
    return joined(arena, list.items, " ");
}

test "a request that its client lets go with the headers it was told and one more has the network's too" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const arena = c.arena();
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
            const asked = try c.begin(expression);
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
}

test "a header that the client was told and leaves out is not sent; one that the network adds is" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const arena = c.arena();
        // Those of the page's own request; its cookies, its referrer and its user agent are the network's to add.
        const theirs = "accept content-type origin " ++ agent;
        for ([_][]const u8{ "/echo", try c.tab.format("{s}/echo", .{c.other}) }) |url| {
            const expression = try fetchOf(c.tab, url, "method: 'POST', body: 'x'");
            const plain = try c.plain(expression);
            for ([_][]const Header{ &.{}, &.{.{ .name = "x-mine", .value = "1" }} }) |headers| {
                const asked = try c.begin(expression);
                try (try c.held()).letGo(headers);
                const more: []const []const u8 = if (headers.len > 0) &.{"x-mine: 1"} else &.{};
                try testing.expectEqualStrings(try lines(arena, plain, theirs, more), try lines(arena, try c.tab.end(asked), "", &.{}));
            }
        }
    }
}

test "a header that the client gives is sent in place of the network's own" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const arena = c.arena();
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
            .{ .{ .name = "authorization", .value = "credentials" }, "credentials" },
            // What the server trusts to tell where the request comes from stays true.
            .{ .{ .name = "Sec-Fetch-Site", .value = "mine" }, "same-origin" },
        };
        for (cases) |case| {
            errdefer std.debug.print("{s}\n", .{case[0].name});
            const asked = try c.begin(expression);
            const held = try c.held();
            try held.letGo(try held.told(&.{case[0].name}, &.{case[0]}));
            const head = try c.tab.end(asked);
            try testing.expectEqualStrings(case[1], events.header(head, case[0].name) orelse return error.NotSent);
            const without = try lines(arena, head, case[0].name, &.{});
            try testing.expectEqual(1, std.mem.count(u8, try lines(arena, head, "", &.{}), "\n") - std.mem.count(u8, without, "\n"));
        }
    }
}

test "a client may not say how the message is sent" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const asked = try c.begin(try fetchOf(c.tab, "/echo", "method: 'POST', body: 'x'"));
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
}

test "the cookies of a held request are those that the browser has as it goes on, and its headers are no redirect's" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const Cookie = struct { name: []const u8, value: []const u8, url: []const u8 };
        const expression = try fetchOf(c.tab, "/echo", "");
        for ([_][]const u8{ "told", "changed" }, 0..) |value, i| {
            const asked = try c.begin(expression);
            const held = try c.held();
            _ = try Tab.browser(&c.fx).ok("Storage.setCookies", .{ .cookies = @as([]const Cookie, &.{.{ .name = "a", .value = value, .url = c.fx.origin }}) });
            // Playwright leaves the cookies that it was told out of its list; a client without headers says nothing of them.
            try held.letGo(if (i == 0) try held.told(&.{"Cookie"}, &.{}) else null);
            try testing.expectEqualStrings(try c.tab.format("a={s}", .{value}), events.header(try c.tab.end(asked), "cookie") orelse return error.NoCookie);
        }
        const asked = try c.begin(try fetchOf(c.tab, "/moved", ""));
        const first = try c.held();
        try first.letGo(try first.told(&.{"Cookie"}, &.{ .{ .name = "Cookie", .value = "mine=1" }, .{ .name = "x-mine", .value = "1" } }));
        try (try c.held()).letGo(null);
        const head = try c.tab.end(asked);
        try testing.expectEqualStrings("a=changed; late=1", events.header(head, "cookie") orelse return error.NoCookie);
        try testing.expectEqual(null, events.header(head, "x-mine"));
        // One that every request of the page has is the client's as well, and it is told of it.
        _ = try c.tab.ok("Network.setExtraHTTPHeaders", .{ .headers = .{ .Cookie = "all=1" } });
        const last = try c.begin(expression);
        const waits = try c.held();
        try testing.expectEqualStrings("all=1", (waits.headers.object.get("Cookie") orelse return error.NotTold).string);
        try waits.letGo(null);
        try testing.expectEqualStrings("all=1", events.header(try c.tab.end(last), "cookie") orelse return error.NoCookie);
    }
}

test "the type of a body that a redirect has taken does not come back with the headers that a client had before it" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const arena = c.arena();
        // Playwright gives a redirect's request the headers of the one before it, for Chrome keeps none of a client's there.
        const cases = [_]struct { []const u8, ?[]const u8 }{ .{ "text/plain;charset=UTF-8", null }, .{ "text/mine", "text/mine" } };
        for (cases) |case| {
            const given, const sent = case;
            errdefer std.debug.print("{s}\n", .{given});
            const asked = try c.begin(try fetchOf(c.tab, "/moved", "method: 'POST', body: 'x'"));
            try (try c.held()).letGo(null);
            const held = try c.held();
            try held.letGo(try held.told(&.{}, &.{ .{ .name = "content-type", .value = given }, .{ .name = "x-mine", .value = "1" } }));
            const head = try c.tab.end(asked);
            try testing.expectEqualStrings("1", events.header(head, "x-mine") orelse return error.NotSent);
            try testing.expectEqualStrings(sent orelse "none", events.header(head, "content-type") orelse "none");
        }
        // A form's that a document answers for.
        c.from = c.fx.rec.log.items.len;
        try c.tab.run("document.body.innerHTML = '<form method=post action=/moved><input name=q value=1></form>'; document.forms[0].submit()");
        const first = try c.held();
        try first.letGo(null);
        const second = try c.held();
        try second.letGo(try second.told(&.{}, &.{.{ .name = "content-type", .value = first.headers.object.get("Content-Type").?.string }}));
        _ = try c.fx.rec.awaitEvent("Page.loadEventFired", c.tab.session, c.from, &.{});
        const head = try lines(arena, try c.tab.says("document.body.textContent"), "", &.{});
        try testing.expect(std.mem.indexOf(u8, head, "content-type") == null);
        try testing.expect(std.mem.indexOf(u8, head, "user-agent") != null);
    }
}
