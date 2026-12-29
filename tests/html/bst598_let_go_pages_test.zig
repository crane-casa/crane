//! A page that the back/forward cache lets go costs one collection, which goes on beside the page that is there (GitHub #2147).
//!
//! The cache keeps the last eight pages of a Browser. From then on each page that a tab opens lets one go, which only a full collection
//! frees. The event loop had two of them for each, one behind the other, while the new page loaded, and what they marked were the eight pages
//! that stay: a page of 4,000 rows took 306 million instructions, and 77 where no page was kept.
//!
//! The tests count collections and nodes, and no time.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const dom = @import("dom");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;
const BackForwardCache = browser_mod.back_forward_cache.BackForwardCache;

const rows = 1500;
/// A page whose script has a list, and looks once at what each row of it has.
const html = "<!doctype html><title>rows</title><ul id=list></ul><script>" ++
    std.fmt.comptimePrint("list.innerHTML = '<li><a href=#>row</a><b>1</b><i>text</i></li>'.repeat({d}); ", .{rows}) ++
    "globalThis.kept = [...list.children]; for (const row of kept) for (const node of row.childNodes) node.isConnected; onload = () => { document.title = 'complete'; };</script>";

const routes = blk: {
    var made: [10]http.Route = undefined;
    for (&made, 0..) |*route, i| route.* = .{ .path = std.fmt.comptimePrint("/{d}", .{i}), .content_type = "text/html", .body = html };
    break :blk made;
};

const Tab = struct {
    server: *http.Server,
    browser: *Browser,
    id: u64,
    /// The next page.
    next: usize = 0,
    /// What one of them holds of the DOM's memory, and its nodes.
    bytes: usize = 0,
    nodes: usize = 0,
    proxy_buf: [64]u8 = undefined,

    fn open(self: *Tab) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes), .browser = undefined, .id = undefined };
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy_buf), .no_proxy = "" } } });
        errdefer self.browser.deinit();
        self.id = try self.browser.createTab(.{});
        try self.go();
        const bytes = self.browser.scope.dom_memory.held();
        const nodes = self.live();
        try self.go();
        self.bytes = self.browser.scope.dom_memory.held() - bytes;
        self.nodes = self.live() - nodes;
        try testing.expect(self.nodes > rows * 7);
        // The cache is full.
        for (0..browser_mod.back_forward_cache.default_size - 1) |_| try self.go();
        try testing.expectEqual(browser_mod.back_forward_cache.default_size, self.cached());
    }

    fn close(self: *Tab) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn cached(self: *const Tab) usize {
        return (self.browser.scope.existing(BackForwardCache) orelse return 0).count();
    }

    /// How many nodes the Browser has.
    fn live(self: *const Tab) usize {
        return dom.instance_bridge.entryCount(self.browser.scope);
    }

    /// The tab goes to its next page, which is there when this returns, and the page that the cache let go has left it.
    fn go(self: *Tab) !void {
        // (More of them than are there at a time.)
        const at = self.next % routes.len;
        self.next += 1;
        const before = self.server.answered(routes[at].path);
        var url: [64]u8 = undefined;
        try self.browser.navigateTraversable(self.id, try std.fmt.bufPrint(&url, "http://bst598.test{s}", .{routes[at].path}));
        const waiting: give_up.Deadline = .default();
        while (self.server.answered(routes[at].path) == before or !self.isComplete(routes[at].path)) {
            if (!waiting.on("the next page")) return error.NoPage;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        while (self.cached() > browser_mod.back_forward_cache.default_size) {
            if (!waiting.on("the page that is let go")) return error.PageStays;
            _ = try self.browser.runEventLoopBlocking(0);
        }
        // What is due in the turns that follow is done in them.
        for (0..8) |_| _ = try self.browser.runEventLoopBlocking(0);
    }

    fn isComplete(self: *Tab, path: []const u8) bool {
        for (self.browser.tabs.items) |tab| {
            const bc = tab.browsing_context orelse continue;
            if (bc.id != self.id) continue;
            const window: *@import("runtime").Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return false));
            const answer = engine.evaluateClassicScriptToString(window.ctx, .{ .utf8 = "location.pathname + document.title" }, "", null, testing.allocator, .{ .report = ignore }) catch return false;
            defer testing.allocator.free(answer);
            return std.mem.startsWith(u8, answer, path) and std.mem.eql(u8, answer[path.len..], "complete");
        }
        return false;
    }

    fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    /// The engine's full collections, but for those that V8 has by the clock.
    fn collections(_: *const Tab) !i64 {
        return try counted("full_gc_count") - try counted("full_gcs_by_the_clock");
    }

    /// How many nodes have a wrapper.
    fn wrappers(_: *const Tab) !i64 {
        return counted("node_wrappers");
    }

    fn counted(name: []const u8) !i64 {
        const counters = try engine.diagnosticCounters(testing.allocator);
        defer testing.allocator.free(counters);
        for (counters) |counter| if (std.mem.eql(u8, counter.name, name)) return @intCast(counter.value);
        return error.NoCounter;
    }
};

test "bst598: a page that the back/forward cache lets go has one full collection, and is gone before many more go" {
    var tab: Tab = undefined;
    try tab.open();
    defer tab.close();
    const before = try tab.collections();
    const kept = tab.live();
    const pages = 12;
    var most: usize = 0;
    for (0..pages) |_| {
        try tab.go();
        most = @max(most, tab.live());
    }
    const after = try tab.collections();
    errdefer std.debug.print("\n{d} full collections for {d} pages of {d} KB, and {d} nodes at the most, {d} of them kept\n", .{ after - before, pages, tab.bytes / 1024, most, kept });
    // (Two for each of them were 24. V8 may have a few of its own.)
    try testing.expect(after - before <= pages + pages / 3);
    // (One that waits for the collection, one that went while it marked, and the new page's own.)
    try testing.expect(most <= kept + 3 * tab.nodes);
    // The last of them needs no further page to go.
    const waiting: give_up.Deadline = .default();
    while (tab.live() > kept + tab.nodes / 2) {
        if (!waiting.on("the pages that were let go are collected")) return error.PagesStay;
        _ = try tab.browser.runEventLoopBlocking(5);
    }
}

test "bst598: a page that the back/forward cache keeps has no wrappers that its script has dropped" {
    var tab: Tab = undefined;
    try tab.open();
    defer tab.close();
    for (0..4) |_| try tab.go();
    const waiting: give_up.Deadline = .default();
    const kept: i64 = browser_mod.back_forward_cache.default_size;
    // A page has its rows and a few other nodes, and dropped the wrappers of three for each row.
    while (try tab.wrappers() > (kept + 1) * (rows + 100) + 3 * rows) {
        std.debug.print("{d} wrappers\n", .{try tab.wrappers()});
        if (!waiting.on("the wrappers that were dropped are gone")) return error.WrappersStay;
        _ = try tab.browser.runEventLoopBlocking(5);
    }
}
