//! A realm's WebAssembly record is the realm's own (node650_wasm_record_test.zig has the documents of a frame), here for the
//! realms that a page has beside its documents': those of an isolated world, which has a global object of its own for each
//! document and one WindowProxy for all that a frame shows; and for a page that the back/forward cache gives back.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const runtime = @import("runtime");
const html = @import("html");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");
const asks = @import("node650_wasm_asks.zig");

const Browser = browser_mod.Browser;
const BackForwardCache = browser_mod.back_forward_cache.BackForwardCache;

const shown = "<!doctype html><body><script>" ++ asks.source ++ "</script></body>";

const routes = [_]http.Route{
    .{ .path = "/a.html", .content_type = "text/html", .body = shown },
    .{ .path = "/b.html", .content_type = "text/html", .body = shown },
};

/// A tab that shows a page of the server's, which the back/forward cache may keep.
const Tab = struct {
    server: *http.Server,
    browser: *Browser,
    context: *html.BrowsingContext,
    proxy: [64]u8 = undefined,

    fn open(self: *Tab) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy), .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        const id = try self.browser.createTab(.{});
        self.context = for (self.browser.tabs.items) |tab| {
            const context = tab.browsing_context orelse continue;
            if (context.id == id) break context;
        } else return error.NoTab;
        try self.goTo("/a.html");
    }

    fn close(self: *Tab) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn goTo(self: *Tab, comptime path: []const u8) !void {
        try self.browser.navigateTraversable(self.context.id, "http://node650.test" ++ path);
        try self.untilItShows(path);
    }

    fn untilItShows(self: *Tab, comptime path: []const u8) !void {
        try self.until(null, "document.readyState === 'complete' && location.pathname === '" ++ path ++ "'");
    }

    /// The realm of the document that the tab shows.
    fn realm(self: *Tab) !runtime.Context {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.context.getActiveWindow() orelse return error.NoWindow));
        return window.ctx;
    }

    /// Turns of the event loop until `condition` holds in `where`, or in the document that the tab shows by then.
    fn until(self: *Tab, where: ?runtime.Context, condition: []const u8) !void {
        const waiting = give_up.Deadline.default();
        while (waiting.on(condition)) {
            const got = try answer(where orelse try self.realm(), condition);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        return error.ConditionNeverMet;
    }

    fn cached(self: *Tab) usize {
        const cache = self.browser.scope.existing(BackForwardCache) orelse return 0;
        return cache.count();
    }
};

fn answer(realm: runtime.Context, source: []const u8) ![]const u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
}

fn expect(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const got = try answer(realm, source);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(expected, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

// Two frames of an isolated world's page, each with a function of the world's in the document that is gone and one in the
// document that is shown: in the first frame the one that is gone asks first, in the second the one that is shown.
test "a realm's WebAssembly record is the realm's own: an isolated world's realm for each document of a frame" {
    var tab: Tab = undefined;
    try tab.open();
    defer tab.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try tab.realm(), tab.context.id, "__node650_wasm__", false);
    try expect(world,
        \\globalThis.frames_here = [0, 1].map(() => { const f = document.createElement('iframe'); f.src = '/a.html'; document.body.append(f); return f; });
        \\globalThis.show = (path) => frames_here.every((f) => f.contentDocument.readyState === 'complete' && f.contentWindow.location.pathname === path);
        \\typeof asks
    , "undefined");
    const ask_in_the_frames = "frames_here.map((f) => f.contentWindow.eval(`" ++ asks.source ++ "asks`));";
    try tab.until(world, "show('/a.html')");
    try expect(world, "globalThis.gone = " ++ ask_in_the_frames ++ " for (const f of frames_here) f.src = '/b.html'; gone.length", "2");
    try tab.until(world, "show('/b.html')");
    try expect(world, "globalThis.now = " ++ ask_in_the_frames ++ " gone.some((f) => now.includes(f))", "false");
    try expect(world, "[gone[0](), now[0](), gone[0]()].join('; ')", "own; own; own");
    try expect(world, "[now[1](), gone[1](), now[1]()].join('; ')", "own; own; own");
    // The world's page, and the page's own world.
    try expect(world, asks.source ++ "asks()", "own");
    try expect(try tab.realm(), "asks()", "own");
}

test "a realm's WebAssembly record is the realm's own: a page that the back/forward cache gives back" {
    var tab: Tab = undefined;
    try tab.open();
    defer tab.close();
    // The first page asks nothing before it is kept, the second asks before it is.
    const first = try tab.realm();
    try tab.goTo("/b.html");
    const second = try tab.realm();
    try testing.expectEqual(@as(usize, 1), tab.cached());
    try expect(second, "asks()", "own");
    try testing.expect(try tab.browser.traverseHistoryByDelta(tab.context.id, -1));
    try tab.untilItShows("/a.html");
    try testing.expectEqual(first, try tab.realm());
    try expect(first, "asks()", "own");
    try testing.expect(try tab.browser.traverseHistoryByDelta(tab.context.id, 1));
    try tab.untilItShows("/b.html");
    try testing.expectEqual(second, try tab.realm());
    try expect(second, "asks()", "own");
}
