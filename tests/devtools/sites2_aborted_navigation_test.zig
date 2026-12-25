//! A client that holds a page's requests and fails a navigation with the reason `Aborted` says "do not go there" (GitHub #1385): the page,
//! or the frame, stays as it is, as after an answer that makes no document (204). With any other reason there is a document for the
//! error. Chrome 160 does the same: its NavigationRequest shows no error page for a request that was called off.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const icon = "<link rel=icon href='data:,'>";
const pages = [_]events.Page{
    .{ "/a", "<!doctype html><title>a</title>" ++ icon ++ "<a id=link href=/gone>x</a><form id=form action=/gone><input id=field name=q></form>", "" },
    .{ "/frames", "<!doctype html><title>frames</title>" ++ icon ++ "<script>heard = []; onload = () => heard.push('page')</script>" ++
        "<iframe id=first src=/gone onload=\"heard.push('first')\"></iframe><iframe id=other src=/c onload=\"heard.push('other')\"></iframe>", "" },
    .{ "/c", "<!doctype html><title>c</title>", "" },
};

/// A client of a tab, which holds each request for `/gone`.
const Client = struct {
    fx: events.Fixture = .{},
    tab: Tab = undefined,

    fn start(self: *Client) !void {
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.tab = .first(&self.fx);
        for ([_][]const u8{ "Page.enable", "Network.enable" }) |method| _ = try self.tab.ok(method, .{});
        _ = try self.tab.ok("Fetch.enable", .{ .patterns = &[_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*/gone*" }} });
    }

    fn stop(self: *Client) void {
        self.fx.stop();
    }

    /// Where the log of what the client is told ends now.
    fn now(self: *Client) usize {
        return self.fx.rec.log.items.len;
    }

    /// Send the page to `path`, and wait for no answer: the id of the command.
    fn navigate(self: *Client, path: []const u8) !i64 {
        return self.fx.rec.send("Page.navigate", try self.tab.format("{{\"url\":\"{s}{s}\"}}", .{ self.fx.origin, path }), self.tab.session);
    }

    /// The request for `/gone` that comes after `from` fails for `reason`.
    fn fail(self: *Client, from: usize, reason: []const u8) !void {
        const paused = self.fx.rec.at(try self.fx.rec.awaitEvent("Fetch.requestPaused", self.tab.session, from, &.{}));
        _ = try self.tab.ok("Fetch.failRequest", .{ .requestId = cdp.stringAt(paused, "params.requestId").?, .errorReason = reason });
    }

    fn hears(self: *Client, method: []const u8, from: usize) !void {
        _ = try self.fx.rec.awaitEvent(method, self.tab.session, from, &.{});
    }

    /// What the client is told of a navigation, since `from`.
    fn told(self: *Client, from: usize) ![]const u8 {
        const arena = self.fx.arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        for (self.fx.rec.log.items[from..]) |message| {
            const method = cdp.stringAt(message.value, "method") orelse continue;
            if (std.mem.eql(u8, method, "Page.frameStartedLoading")) try out.appendSlice(arena, " started");
            if (std.mem.eql(u8, method, "Page.frameStoppedLoading")) try out.appendSlice(arena, " stopped");
            if (std.mem.eql(u8, method, "Page.frameNavigated")) try out.appendSlice(arena, " navigated");
            if (std.mem.eql(u8, method, "Network.loadingFailed")) try out.print(arena, " {s}", .{cdp.stringAt(message.value, "params.errorText").?});
        }
        return std.mem.trim(u8, out.items, " ");
    }
};

const where = "[location.pathname + location.hash, document.title, document.getElementById('field') ? field.value : 'no field'].join(' ')";

test "a page stays where it is when its client calls the navigation off, whoever began it" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    for ([_][]const u8{ "link.click()", "form.submit()", "location.href = '/gone'" }) |act| {
        try c.tab.go("/a");
        try c.tab.run("field.value = 'typed'; history.pushState(1, '', '#x')");
        const from = c.now();
        try c.tab.run(act);
        try c.fail(from, "Aborted");
        try c.hears("Page.frameStoppedLoading", from);
        try testing.expectEqualStrings("/a#x a typed", try c.tab.says(where));
        try testing.expectEqualStrings("started net::ERR_ABORTED stopped", try c.told(from));
    }
    // The client's own: its command is told so.
    const from = c.now();
    const id = try c.navigate("/gone");
    try c.fail(from, "Aborted");
    try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(try c.fx.rec.result(id), "errorText").?);
    try testing.expectEqualStrings("/a#x a typed", try c.tab.says(where));
}

test "a navigation that fails for another reason has a document for the error" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    for ([_][]const u8{ "Failed", "ConnectionRefused", "NameNotResolved", "BlockedByClient", "BlockedByResponse" }) |reason| {
        try c.tab.go("/a");
        const from = c.now();
        try c.tab.run("link.click()");
        try c.fail(from, reason);
        try c.hears("Page.frameNavigated", from);
        try testing.expectEqualStrings("no field", try c.tab.says("document.getElementById('field') ? 'the page' : 'no field'"));
    }
}

test "a frame stays where it is when a client calls its navigation off, and nobody hears it load" {
    var c: Client = .{};
    try c.start();
    defer c.stop();
    var from = c.now();
    _ = try c.navigate("/frames");
    try c.fail(from, "Aborted");
    try c.hears("Page.loadEventFired", from);
    // (Its first document, which the page may touch.)
    const frames = "[heard.join(), first.contentDocument.URL, other.contentDocument.title].join(' ')";
    try testing.expectEqualStrings("other,page about:blank c", try c.tab.says(frames));
    for ([_][]const u8{ "other.src = '/gone'", "other.contentWindow.location.href = '/gone'" }) |act| {
        from = c.now();
        try c.tab.run(act);
        try c.fail(from, "Aborted");
        try c.hears("Page.frameStoppedLoading", from);
        try testing.expectEqualStrings("other,page about:blank c", try c.tab.says(frames));
        try testing.expectEqualStrings("started net::ERR_ABORTED stopped", try c.told(from));
    }
}
