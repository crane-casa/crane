//! Three answers of a frame: the load event of a `frame` element whose address is a script's, the `referrerpolicy` that a `frame` element does not have, and
//! where a frame goes whose `javascript:` address submits a form and gives a text too. (upstream: html/semantics/embedded-content/the-frame-element/
//! frame-javascript-url-load-event.html, referrer-policy/generic/unsupported-elements.html, html/semantics/forms/form-submission-0/
//! jsurl-form-submit.tentative.html)
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

const routes = [_]http.Route{
    .{ .path = "/child.html", .content_type = "text/html", .body = "<!doctype html>child" },
    .{ .path = "/form.html", .content_type = "text/html", .body = "<!doctype html>form" },
    .{ .path = "/asks.html", .content_type = "text/html", .body = "<!doctype html><form id=f action='/form.html'></form><a id=both href=\"javascript:f.submit(); 'text'\">x</a><a id=text href=\"javascript:'text'\">x</a>" },
};

const Fixture = struct {
    server: *http.Server,
    proxy_buf: [64]u8 = undefined,
    browser: *browser_mod.Browser = undefined,

    fn start(self: *Fixture) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("about:blank", .window);
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://site.test/page.html" });
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn run(self: *Fixture, script: []const u8) !void {
        try (self.browser.current_context orelse return error.NoPage).runScript(script);
        try loop_settle.settle(self.browser);
    }

    fn expect(self: *Fixture, expected: []const u8, expression: []const u8) !void {
        const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(expression, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(expected, said);
    }
};

fn frameElements() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.run(
        \\globalThis.heard = [];
        \\globalThis.made = {};
        \\for (const [name, attributes] of Object.entries({ script: { src: "javascript:void parent.heard.push('ran')" }, child: { src: '/child.html', referrerpolicy: 'no-referrer' } })) {
        \\  const frame = made[name] = document.createElement('frame');
        \\  for (const [key, value] of Object.entries(attributes)) frame.setAttribute(key, value);
        \\  frame.onload = () => heard.push('load ' + name);
        \\  document.body.append(frame);
        \\}
    );
    try fixture.expect("load child,load script,ran", "heard.sort().join()");
    try fixture.expect("http://site.test/page.html", "made.child.contentDocument.referrer");
    // No load event for a script that the element gets later.
    try fixture.run("heard.length = 0; made.child.src = \"javascript:void parent.heard.push('ran')\"");
    try fixture.expect("ran", "heard.join()");
}

test "a frame element with a javascript: address loads, and its referrerpolicy attribute says nothing" {
    try helpers.onFreshThread(frameElements);
}

fn submitted() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    for ([_][2][]const u8{ .{ "both", "form" }, .{ "text", "text" } }) |case| {
        try fixture.run("document.body.innerHTML = '<iframe src=\"/asks.html\"></iframe>'");
        const script = try std.fmt.allocPrint(testing.allocator, "frames[0].document.getElementById('{s}').click()", .{case[0]});
        defer testing.allocator.free(script);
        try fixture.run(script);
        try fixture.expect(case[1], "frames[0].document.body.textContent");
    }
}

test "a form that a javascript: address submits goes before the text that it gives" {
    try helpers.onFreshThread(submitted);
}
