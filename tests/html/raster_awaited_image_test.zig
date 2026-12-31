//! `html.page_picture.awaitsImage` (GitHub #717): a picture of a page is made when the images that it has asked for are there. One that is on its way is waited for, wherever the page has it; one that is far
//! below the window is not.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const http = @import("module1_http_server.zig");

const svg = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'/>";
const routes = [_]http.Route{
    .{ .path = "/image.svg", .content_type = "image/svg+xml", .body = svg, .held = true },
    .{ .path = "/lazy.svg", .content_type = "image/svg+xml", .body = svg, .held = true },
    .{ .path = "/shadow.svg", .content_type = "image/svg+xml", .body = svg, .held = true },
    .{ .path = "/background.svg", .content_type = "image/svg+xml", .body = svg, .held = true },
    .{ .path = "/far.svg", .content_type = "image/svg+xml", .body = svg },
};

/// What a script adds to the page, and what it asks for.
const cases = [_]struct { add: []const u8, path: []const u8 }{
    .{ .add = "document.body.prepend(Object.assign(new Image(20, 20), { src: '/image.svg' }))", .path = "/image.svg" },
    .{ .add = "document.body.prepend(Object.assign(new Image(20, 20), { loading: 'lazy', src: '/lazy.svg' }))", .path = "/lazy.svg" },
    .{ .add = "document.querySelector('p').attachShadow({ mode: 'closed' }).innerHTML = '<img src=/shadow.svg>'", .path = "/shadow.svg" },
    .{ .add = "document.querySelector('div').style.backgroundImage = 'url(/background.svg)'", .path = "/background.svg" },
};

fn check() !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const url = "http://awaited.test/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><div style='width: 20px; height: 20px'></div><p></p><div style='height: 2000vh'></div><img loading=lazy src=/far.svg style='width: 20px; height: 20px'>", .{ .base_url = url });
    const document = page.document_instance orelse return error.NoDocument;
    // Its image waits until somebody scrolls there.
    try testing.expect(!html.page_picture.awaitsImage(document));
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.path});
        testing.allocator.free(try page.evaluateScriptToString(case.add, testing.allocator));
        const asked: give_up.Deadline = .default();
        while (server.count(case.path) == 0 and asked.on(case.path)) _ = try browser.runEventLoopBlocking(10);
        try testing.expect(html.page_picture.awaitsImage(document));
        server.release(case.path);
        const come: give_up.Deadline = .default();
        while (html.page_picture.awaitsImage(document) and come.on("the image")) _ = try browser.runEventLoopBlocking(10);
        try testing.expect(!html.page_picture.awaitsImage(document));
    }
    try testing.expectEqual(0, server.count("/far.svg"));
}

test "a page awaits the images that it has asked for, and not one that is far below its window" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try check();
}
