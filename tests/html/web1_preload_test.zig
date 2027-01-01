//! What a page preloads (HTML 4.6.8.20): the picture that fits, and nothing that its media, its type or its source set rule out, whether the link's element asks for it or the
//! parser that runs ahead.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const give_up = @import("give_up");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;
const page_url = "http://own.test/page.html";

/// A page at `page_url` and what it asks for, from a server that is the Browser's proxy.
const Page = struct {
    server: *http.Server,
    browser: *Browser,
    routes: []http.Route,

    /// `head`: the type of the page's answer, and its other header fields behind it.
    fn open(files: []const []const u8, head: []const u8, text: []const u8) !Page {
        const routes = try testing.allocator.alloc(http.Route, files.len + 2);
        errdefer testing.allocator.free(routes);
        for (files, routes[0..files.len]) |path, *route| route.* = .{ .path = path, .body = "x", .content_type = if (std.mem.endsWith(u8, path, ".js")) "text/javascript" else "image/png" };
        routes[files.len] = .{ .path = "/page.html", .body = text, .content_type = head };
        routes[files.len + 1] = .{ .path = "/held.js", .body = "", .held = true };
        const server = try http.Server.start(testing.allocator, routes);
        errdefer server.stop();
        var buffer: [64]u8 = undefined;
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
        errdefer browser.deinit();
        try browser.navigate(page_url, .window);
        return .{ .server = server, .browser = browser, .routes = routes };
    }

    fn close(self: Page) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.free(self.routes);
    }

    fn run(self: Page, source: []const u8) !void {
        try loop_settle.settle(self.browser);
        try (self.browser.current_context orelse return error.NoPage).runScript(source);
        try loop_settle.settle(self.browser);
    }

    /// Until each of `files` has been asked for, while the page waits for its held script.
    fn untilAsked(self: Page, files: []const []const u8) !void {
        const waiting: give_up.Deadline = .default();
        for (files) |path| while (self.server.count(path) == 0) {
            try waiting.check(path);
            _ = try self.browser.runEventLoopBlocking(1);
        };
    }

    /// How often each of `files` was asked for, in their order.
    fn expect(self: Page, files: []const []const u8, want: []const u32) !void {
        for (files, want) |path, times| testing.expectEqual(times, self.server.count(path)) catch |err| {
            std.debug.print("{s}\n", .{path});
            return err;
        };
    }

    fn expectSays(self: Page, want: []const u8, source: []const u8) !void {
        const said = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(want, said);
    }
};

const make =
    \\globalThis.make = (said) => { const link = document.createElement('link'); link.rel = 'preload'; link.as = 'image'; for (const n in said) link.setAttribute(n, said[n]); document.head.append(link); return link; };
;

test "a preload whose media does not match is fetched once it does, and not again (GitHub #1616)" {
    const files = [_][]const u8{ "/wide.png", "/narrow.png" };
    const page = try Page.open(&files, "text/html", "<!doctype html><script>" ++ make ++ "</script>");
    defer page.close();
    try page.run("globalThis.wide = make({ href: '/wide.png', media: '(min-width: 90000px)' }); globalThis.narrow = make({ href: '/narrow.png', media: '(max-width: 89999px)' });");
    try page.expect(&files, &.{ 0, 1 });
    try page.run("wide.media = '(min-width: 80000px)'; narrow.media = '(max-width: 79999px)'; narrow.removeAttribute('media');");
    try page.expect(&files, &.{ 0, 1 });
    try page.run("wide.removeAttribute('media');");
    try page.expect(&files, &.{ 1, 1 });
}

test "a preload of a picture takes the source that an img would, and the img takes it from there (GitHub #1616)" {
    const files = [_][]const u8{ "/given.png", "/small.png", "/large.png", "/one.png", "/two.png" };
    const page = try Page.open(&files, "text/html", "<!doctype html><script>" ++ make ++ "</script>");
    defer page.close();
    try page.run("make({ href: '/given.png', imagesrcset: '/small.png 100w, /large.png 900w', imagesizes: '90px' });");
    try page.expect(&files, &.{ 0, 1, 0, 0, 0 });
    try page.run("make({ imagesrcset: '/one.png 1x, /two.png 2x' }); make({ imagesrcset: '' }); make({ imagesrcset: '/two.png 0w' });");
    try page.expect(&files, &.{ 0, 1, 0, 1, 0 });
    try page.run("const i = new Image(); i.sizes = '90px'; i.srcset = '/small.png 100w, /large.png 900w'; i.src = '/given.png'; document.body.append(i);");
    try page.expect(&files, &.{ 0, 1, 0, 1, 0 });
    try page.expectSays("1", "performance.getEntriesByName(new URL('/small.png', location).href).length + ''");
    // With no source in the set, its href is the one.
    try page.run("make({ href: '/given.png', imagesrcset: '' });");
    try page.expect(&files, &.{ 1, 1, 0, 1, 0 });
}

test "a preload of a type that Crane has no use for is not fetched (GitHub #1616)" {
    const files = [_][]const u8{ "/a.png", "/b.png", "/c.png", "/d.png" };
    const page = try Page.open(&files, "text/html", "<!doctype html><script>" ++ make ++ "</script>");
    defer page.close();
    try page.run("make({ href: '/a.png', type: 'image/foobar' }); make({ href: '/b.png', as: 'font', crossorigin: '', type: 'font/foobar' }); make({ href: '/c.png', type: 'image/png' }); make({ href: '/d.png', as: 'font', crossorigin: '', type: 'font/woff2' });");
    try page.expect(&files, &.{ 0, 0, 1, 1 });
}

test "the parser that runs ahead preloads what the elements would (GitHub #1616)" {
    const files = [_][]const u8{ "/wide.png", "/narrow.png", "/given.png", "/small.png", "/large.png", "/one.png", "/type.png", "/last.png" };
    const page = try Page.open(&files, "text/html",
        \\<!doctype html><script src=/held.js></script>
        \\<link rel=preload as=image href=/wide.png media="(min-width: 90000px)"><link rel=preload as=image href=/narrow.png media="(max-width: 89999px)">
        \\<link rel=preload as=image href=/given.png imagesrcset="/small.png 100w, /large.png 900w" imagesizes=90px><link rel=preload as=image imagesrcset="/one.png 1x">
        \\<link rel=preload as=image href=/type.png type=image/foobar><link rel=preload as=image href=/last.png>
    );
    defer page.close();
    try page.untilAsked(&.{ "/narrow.png", "/small.png", "/one.png", "/last.png" });
    try page.expect(&files, &.{ 0, 1, 0, 1, 0, 1, 0, 1 });
    page.server.release("/held.js");
    try loop_settle.settle(page.browser);
    try page.expect(&files, &.{ 0, 1, 0, 1, 0, 1, 0, 1 });
}
