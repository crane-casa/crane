//! Who may move the focus in a frame (HTML 6.6.6, "allow focus steps"): a frame of another site not by itself, but where its page gives it leave, or the focus
//! is in it already; and it is who asks that is asked, not who gets the focus. (upstream: permissions-policy/experimental-features/
//! focus-without-user-activation-*.html)
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

const routes = [_]http.Route{
    .{ .path = "/page", .content_type = "text/html", .body = "<!doctype html><title>page</title><input id=own><script>globalThis.said = []; onmessage = (event) => said.push(event.data);</script>" },
    .{ .path = "/frame", .content_type = "text/html", .body = "<!doctype html><input id=one><input id=two><script>onmessage = (event) => { eval(event.data); parent.postMessage(document.activeElement.id || '-', '*'); };</script>" },
};

const Fixture = struct {
    server: *http.Server,
    proxy_buf: [64]u8 = undefined,
    browser: *browser_mod.Browser = undefined,

    fn open(self: *Fixture) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("http://page.localhost/page", .window);
        try loop_settle.settle(self.browser);
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: *Fixture, comptime script: []const u8, args: anytype) !void {
        const source = try std.fmt.allocPrint(testing.allocator, script, args);
        defer testing.allocator.free(source);
        try (self.browser.current_context orelse return error.NoPage).runScript(source);
        try loop_settle.settle(self.browser);
    }

    fn expect(self: *Fixture, expected: []const u8, expression: []const u8) !void {
        const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(expression, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(expected, said);
    }

    /// A frame of `site` with that `allow`, and the focus in the page's own field.
    fn frame(self: *Fixture, site: []const u8, allow: []const u8) !void {
        try self.run("document.querySelector('iframe')?.remove(); document.body.append(Object.assign(document.createElement('iframe'), {{ id: 'f', allow: \"{s}\", src: 'http://{s}.localhost/frame' }}))", .{ allow, site });
        try self.run("own.focus(); said.length = 0", .{});
    }
};

fn leave() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.stop();
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "other", "", false },
        .{ "other", "focus-without-user-activation *", true },
        .{ "page", "", true },
        .{ "page", "focus-without-user-activation 'none'", false },
    }) |case| {
        errdefer std.debug.print("{s} with {s}\n", .{ case[0], case[1] });
        const may = case[2];
        try fixture.frame(case[0], case[1]);
        try fixture.run("f.contentWindow.postMessage('one.focus()', '*')", .{});
        try fixture.expect(if (may) "one f" else "- own", "said.join() + ' ' + document.activeElement.id");
        try fixture.frame(case[0], case[1]);
        try fixture.run("f.contentWindow.postMessage('window.focus()', '*')", .{});
        try fixture.expect(if (may) "- f" else "- own", "said.join() + ' ' + document.activeElement.id");
        // The page gives it the focus: then it goes from field to field.
        try fixture.frame(case[0], case[1]);
        try fixture.run("f.focus(); f.contentWindow.postMessage('one.focus()', '*'); f.contentWindow.postMessage('two.focus()', '*')", .{});
        try fixture.expect("one,two f", "said.join() + ' ' + document.activeElement.id");
        // And takes it away: the frame does not get it back by itself.
        try fixture.run("own.focus(); said.length = 0; f.contentWindow.postMessage('two.blur(); one.focus()', '*')", .{});
        try fixture.expect(if (may) "one f" else "- own", "said.join() + ' ' + document.activeElement.id");
    }
}

test "a frame takes the focus where its page gives it leave, and moves the focus that is in it" {
    try helpers.onFreshThread(leave);
}

fn asker() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.stop();
    try fixture.frame("page", "focus-without-user-activation 'none'");
    try fixture.run("f.contentDocument.getElementById('two').focus()", .{});
    try fixture.expect("two f", "f.contentDocument.activeElement.id + ' ' + document.activeElement.id");
    try fixture.frame("page", "focus-without-user-activation 'none'");
    try fixture.run("own.blur(); f.contentWindow.postMessage('parent.own.focus()', '*')", .{});
    try fixture.expect("none", "document.activeElement.id || 'none'");
}

test "it is the document that asks whose leave counts" {
    try helpers.onFreshThread(asker);
}

fn stays() !void {
    var fixture: Fixture = undefined;
    try fixture.open();
    defer fixture.stop();
    for ([_][]const u8{ "f.contentWindow.focus()", "f.focus()", "f.contentWindow.postMessage('window.focus()', '*')" }) |way| {
        errdefer std.debug.print("{s}\n", .{way});
        try fixture.frame("page", "");
        try fixture.run("f.contentDocument.getElementById('two').focus()", .{});
        try fixture.run("{s}", .{way});
        try fixture.expect("two true f", "f.contentDocument.activeElement.id + ' ' + f.contentDocument.getElementById('two').matches(':focus') + ' ' + document.activeElement.id");
    }
    try fixture.run("own.focus(); window.focus()", .{});
    try fixture.expect("own", "document.activeElement.id");
}

test "a page that asks for the focus leaves it with the field in it that has it" {
    try helpers.onFreshThread(stays);
}
