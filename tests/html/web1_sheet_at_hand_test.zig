//! A link to a style sheet that the page has: the sheet is the link's before the script that put it in goes on (GitHub #2542). Each component of a page has
//! a link to the same sheet in its shadow tree. (upstream: html/semantics/document-metadata/the-link-element/link-rel-attribute.html)
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const testing = std.testing;

const green = ".g { color: rgb(0, 128, 0) }";
const long = green ++ "/*" ++ @as([64 * 1024]u8, @splat('x')) ++ "*/";

const routes = [_]http.Route{
    .{ .path = "/fresh.css", .content_type = "text/css", .body = green },
    .{ .path = "/stale.css", .content_type = "text/css", .body = green, .cache_control = "no-cache" },
    .{ .path = "/never.css", .content_type = "text/css", .body = green, .cache_control = "no-store" },
    .{ .path = "/long.css", .content_type = "text/css", .body = long, .cache_control = "no-cache" },
    .{ .path = "/clears", .content_type = "text/plain", .body = "x", .headers = "Clear-Site-Data: \"cache\"\r\n" },
    .{ .path = "/page.html", .content_type = "text/html", .body = "<!doctype html><link rel=stylesheet href=/stale.css><body><script>" ++ add ++ "globalThis.was = document.readyState + ' ' + add('/stale.css').now</script>" },
};

/// A component with a link to a sheet and a paragraph: whether the paragraph is green at once.
const add =
    \\globalThis.heard = [];
    \\globalThis.add = (href, attributes = {}) => {
    \\  const host = document.body.appendChild(document.createElement('div')), root = host.attachShadow({ mode: 'open' });
    \\  const link = Object.assign(document.createElement('link'), { rel: 'stylesheet', href, ...attributes });
    \\  const text = Object.assign(document.createElement('p'), { className: 'g' });
    \\  link.onload = () => heard.push('load'); link.onerror = () => heard.push('error');
    \\  root.append(link, text);
    \\  return Object.assign(host, { link, now: getComputedStyle(text).color == 'rgb(0, 128, 0)' });
    \\};
;

const Fixture = struct {
    server: *http.Server,
    proxy_buf: [64]u8 = undefined,
    browser: *browser_mod.Browser = undefined,

    fn start(self: *Fixture) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
    }

    fn open(self: *Fixture) !void {
        try self.browser.navigate("about:blank", .window);
        const page = self.browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://shop.localhost/page.html" });
        try loop_settle.settle(self.browser);
        try self.run(add);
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
        try loop_settle.settle(self.browser);
        try testing.expectEqualStrings(expected, said);
    }
};

fn loaded() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.open();
    // Its server wants to be asked each time; the first link that uses it will do for the others.
    try fixture.expect("false", "(globalThis.first = add('/stale.css')).now");
    try fixture.expect("load", "heard.join()");
    // `load` comes in a task of its own.
    try fixture.expect("true load", "(globalThis.second = add('/stale.css')).now + ' ' + heard.join()");
    try fixture.expect("load,load", "heard.join()");
    try testing.expectEqual(@as(u32, 1), fixture.server.count("/stale.css"));
    try fixture.expect("1", "second.link.sheet.cssRules.length");
    try fixture.expect("1", "performance.getEntriesByType('resource').filter(entry => entry.name.endsWith('/stale.css')).length");
    // Another way to ask, and an address that is set again.
    try fixture.expect("false", "add('/stale.css', { integrity: 'sha256-AAAA' }).now");
    try testing.expectEqual(@as(u32, 2), fixture.server.count("/stale.css"));
    try fixture.run("second.link.href = 'stale.css'");
    try testing.expectEqual(@as(u32, 3), fixture.server.count("/stale.css"));
    try fixture.expect("true", "add('/stale.css').now");
    try testing.expectEqual(@as(u32, 3), fixture.server.count("/stale.css"));
    // Nobody uses it any more.
    try fixture.run("document.body.replaceChildren()");
    try fixture.expect("false", "add('/stale.css').now");
    try testing.expectEqual(@as(u32, 4), fixture.server.count("/stale.css"));
    // What is fresh is at hand with nobody to use it; what nobody may keep never is, and what is too long neither.
    for ([_][4][]const u8{ .{ "/fresh.css", "false", "true", "true" }, .{ "/never.css", "false", "false", "false" }, .{ "/long.css", "false", "false", "false" } }) |case| {
        var script: [64]u8 = undefined;
        const one = try std.fmt.bufPrint(&script, "add('{s}').now", .{case[0]});
        try fixture.expect(case[1], one);
        try fixture.expect(case[2], one);
        try fixture.run("document.body.replaceChildren()");
        try fixture.expect(case[3], one);
        try fixture.run("document.body.replaceChildren()");
    }
    try testing.expectEqual(@as(u32, 1), fixture.server.count("/fresh.css"));
    try testing.expectEqual(@as(u32, 3), fixture.server.count("/never.css"));
}

test "a link to a style sheet that another link of the page uses, or that is fresh, has it at once" {
    try helpers.onFreshThread(loaded);
}

fn cleared() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.open();
    try fixture.run("add('/stale.css')");
    try fixture.run("fetch('/clears')");
    try fixture.expect("false", "add('/stale.css').now");
    try testing.expectEqual(@as(u32, 2), fixture.server.count("/stale.css"));
}

test "a server that has its site's caches cleared is asked for the sheet again" {
    try helpers.onFreshThread(cleared);
}

fn hundred() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.open();
    try fixture.run("add('/stale.css')");
    try fixture.expect("100", "Array.from({ length: 100 }, () => add('/stale.css')).filter(host => host.now).length");
    try fixture.expect("101", "heard.length");
    try testing.expectEqual(@as(u32, 1), fixture.server.count("/stale.css"));
}

test "a hundred components have one style sheet, and none is seen without it" {
    try helpers.onFreshThread(hundred);
}

fn loading() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.browser.navigate("http://shop.localhost/page.html", .window);
    try loop_settle.settle(fixture.browser);
    // (The script waits for the sheet of the link before it.)
    try fixture.expect("loading true", "was");
    try testing.expectEqual(@as(u32, 1), fixture.server.count("/stale.css"));
    // What the page has loaded stays at hand afterwards.
    try fixture.expect("true", "add('/stale.css').now");
}

test "while the page loads its sheets are at hand for another link" {
    try helpers.onFreshThread(loading);
}
