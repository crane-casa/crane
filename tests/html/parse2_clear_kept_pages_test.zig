//! `Clear-Site-Data: "cache"` and the pages that a tab keeps for going back (Clear Site Data 4.2.3, "caches beyond a pure network cache"; GitHub
//! #1214; WPT clear-site-data/clear-cache-bfcache.https.html): one of the site that the header is of is made again when the tab goes back to
//! it, one with a frame of that site too, and nobody else's. Chrome 160 goes by the page alone, whose frames it does not look at.
//!
//! The pages are on names below localhost, whose origins are trustworthy with http, each a site of its own. The test's server is the
//! Browser's proxy.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const Browser = @import("browser").Browser;

const routes = [_]http.Route{
    .{ .path = "/first", .content_type = "text/html", .body = "<!doctype html><title>first</title>" },
    .{ .path = "/framed", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe src='http://shop.localhost/first'></iframe>" },
    .{ .path = "/next", .content_type = "text/html", .body = "<!doctype html><title>next</title>" },
    .{ .path = "/clear", .body = "bye", .cache_control = "no-store", .headers = "Clear-Site-Data: \"cache\"\r\n" },
    .{ .path = "/cookies", .body = "bye", .cache_control = "no-store", .headers = "Clear-Site-Data: \"cookies\", \"storage\"\r\n" },
};

fn goBack() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://shop.localhost/next", .window);
    try loop_settle.settle(browser);
    const Case = struct { left: []const u8, next: []const u8, asks: []const u8, kept: bool };
    for ([_]Case{
        .{ .left = "http://shop.localhost/first", .next = "http://shop.localhost/next", .asks = "http://shop.localhost/clear", .kept = false },
        .{ .left = "http://shop.localhost/first", .next = "http://shop.localhost/next", .asks = "http://pay.localhost/clear", .kept = true },
        .{ .left = "http://shop.localhost/first", .next = "http://shop.localhost/next", .asks = "http://shop.localhost/cookies", .kept = true },
        // What is of the site below another page is not what its own pages keep.
        .{ .left = "http://shop.localhost/first", .next = "http://news.localhost/next", .asks = "http://shop.localhost/clear", .kept = true },
        // A frame of the site, below the same page as the one that asks.
        .{ .left = "http://news.localhost/framed", .next = "http://news.localhost/next", .asks = "http://shop.localhost/clear", .kept = false },
        .{ .left = "http://news.localhost/framed", .next = "http://news.localhost/next", .asks = "http://pay.localhost/clear", .kept = true },
    }) |case| {
        errdefer std.debug.print("{s} left for {s}, which asks {s}\n", .{ case.left, case.next, case.asks });
        try browser.navigateInPlace(case.left);
        try loop_settle.settle(browser);
        try run(browser, "globalThis.mark = 'as it was left'");
        try browser.navigateInPlace(case.next);
        try loop_settle.settle(browser);
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.asked = false; fetch('{s}', {{ mode: 'no-cors', credentials: 'include' }}).then(() => {{ asked = true; }})", .{case.asks});
        defer testing.allocator.free(source);
        try run(browser, source);
        try expect(browser, "String(asked)", "true");
        try run(browser, "history.back()");
        try expect(browser, "document.title + ', ' + (globalThis.mark ?? 'made again')", if (case.kept) (if (case.left[case.left.len - 1] == 'd') "framed, as it was left" else "first, as it was left") else (if (case.left[case.left.len - 1] == 'd') "framed, made again" else "first, made again"));
    }
}

fn run(browser: *Browser, source: []const u8) !void {
    try (browser.current_context orelse return error.NoPage).runScript(source);
    try loop_settle.settle(browser);
}

fn expect(browser: *Browser, source: []const u8, want: []const u8) !void {
    const got = try (browser.current_context orelse return error.NoPage).evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "going back to a page of an origin whose cache was cleared makes it again, and nobody else's (GitHub #1214)" {
    try helpers.onFreshThread(goBack);
}
