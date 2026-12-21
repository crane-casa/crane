//! A top-level document's media values - what its media queries read - are
//! built once and kept while nothing they read moved (GitHub #598 round 2):
//! every input of them is pushed to the Browser's layout inputs counter
//! (Navigables.layout_inputs) - the window's size, the host's emulated
//! media, print media and screen, the platform's screen and its user
//! preferences - and a style read compares that counter, with scripting,
//! the platform's preferences and (with no reported screen) its screen read
//! directly, with the stamp the kept values were built at. These tests pin
//! that the kept values are taken on reads with nothing changed, and that
//! each input changes the next read - a platform change read before its
//! event's task runs too, with the Debug build's comparison silent.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const dom = @import("dom");
const runtime = @import("runtime");
const platform = @import("platform");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/media.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn document(self: Page) *runtime.Instance {
        return self.browser.current_context.?.document_instance.?;
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const value = try context.evaluateScriptToString(source, testing.allocator);
        testing.allocator.free(value);
    }

    fn expectEval(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }

    fn until(self: Page, condition: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        var turns: usize = 0;
        while (turns < 500) : (turns += 1) {
            const got = try context.evaluateScriptToString(condition, testing.allocator);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }

    fn bp(self: Page) !*platform.BrowserPlatform {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return html.platform_state.of(realm) orelse error.NoBrowserPlatform;
    }

    fn top(self: Page) !*html.window.BrowsingContext {
        const tab = self.browser.hostTraversableId() orelse return error.NoTab;
        const navigables = dom.browser_state.existingNavigablesIn(self.browser.scope) orelse return error.NoNavigables;
        return navigables.byId(tab) orelse error.NoTab;
    }

    fn resize(self: Page, width: i32, height: i32) !void {
        const tab = self.browser.hostTraversableId() orelse return error.NoTab;
        try browser_mod.viewport.setWindowBounds(self.browser.scope, tab, .{ .width = width, .height = height });
    }

    fn cacheHits(self: Page) !u64 {
        const state = dom.document_state.Registry.get(self.document()) orelse return error.NoDocumentState;
        return state.kept_media_reads;
    }
};

/// One element per media input; each one's color says which way its query
/// went.
const page_markup =
    \\<!doctype html><html><head><style>
    \\div { color: rgb(0, 0, 0) }
    \\@media (max-width: 300px) { #w { color: rgb(1, 0, 0) } }
    \\@media (prefers-color-scheme: dark) { #d { color: rgb(2, 0, 0) } }
    \\@media print { #p { color: rgb(3, 0, 0) } }
    \\@media (max-device-width: 500px) { #s { color: rgb(4, 0, 0) } }
    \\@media (prefers-reduced-motion: reduce) { #m { color: rgb(5, 0, 0) } }
    \\</style></head><body>
    \\<div id=w></div><div id=d></div><div id=p></div><div id=s></div><div id=m></div>
    \\<script>globalThis.color = (id) => getComputedStyle(document.getElementById(id)).color;</script>
    \\</body></html>
;

fn openPage() !Page {
    const page = try Page.open(page_markup);
    errdefer page.close();
    try page.resize(1000, 600);
    try page.expectEval("[color('w'), color('d'), color('p'), color('s'), color('m')].join(' ')", "rgb(0, 0, 0) rgb(0, 0, 0) rgb(0, 0, 0) rgb(0, 0, 0) rgb(0, 0, 0)");
    return page;
}

test "bst598: style reads with nothing changed take the kept media values - the fast path engaged" {
    const page = try openPage();
    defer page.close();
    const before = try page.cacheHits();
    try page.expectEval("let k = 0; for (let i = 0; i < 100; i++) k += color('w').length; String(k)", "1200");
    try testing.expect(try page.cacheHits() >= before + 99);
}

test "bst598: the window's size changes the next style read's media values" {
    const page = try openPage();
    defer page.close();
    try page.resize(280, 600);
    try page.expectEval("color('w')", "rgb(1, 0, 0)");
    try page.resize(1000, 600);
    try page.expectEval("color('w')", "rgb(0, 0, 0)");
}

test "bst598: the host's emulated media, print media and screen, and their clear, change the next style read's media values" {
    const page = try openPage();
    defer page.close();
    const top = try page.top();
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try page.expectEval("color('d')", "rgb(2, 0, 0)");
    top.host_overrides.setMedia(1, .{ .media_type = .print });
    try page.expectEval("[color('d'), color('p')].join(' ')", "rgb(0, 0, 0) rgb(3, 0, 0)");
    top.host_overrides.setScreen(1, .{ .width = 390, .height = 844, .device_pixel_ratio = 3, .orientation = .{ .type = .portrait_primary, .angle = 0 } });
    try page.expectEval("color('s')", "rgb(4, 0, 0)");
    top.host_overrides.clearOwnedBy(testing.allocator, 1);
    try page.expectEval("[color('p'), color('s')].join(' ')", "rgb(0, 0, 0) rgb(0, 0, 0)");
}

test "bst598: a platform user preference change, told as the platform's event, changes the next style read's media values" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openPage();
    defer page.close();
    const bp = try page.bp();
    platform.adapter.setUserPreferences(bp, .{ .color_scheme = .dark, .reduced_motion = .reduce });
    platform.adapter.postEvent(bp, &.{ .kind = .preferences_changed, .preferences = .{ .color_scheme = .dark, .reduced_motion = .reduce } });
    try page.until("color('d') === 'rgb(2, 0, 0)'");
    try page.expectEval("color('m')", "rgb(5, 0, 0)");
    platform.adapter.setUserPreferences(bp, .{});
    platform.adapter.postEvent(bp, &.{ .kind = .preferences_changed, .preferences = .{} });
    try page.until("color('d') === 'rgb(0, 0, 0)'");
    try page.expectEval("color('m')", "rgb(0, 0, 0)");
}

test "bst598: the platform's screen change, told as its event, changes the next style read's media values" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openPage();
    defer page.close();
    const bp = try page.bp();
    const tab = page.browser.hostTraversableId() orelse return error.NoTab;
    platform.adapter.postEvent(bp, &.{ .kind = .screen_changed, .tab = tab, .screen = .{ .width = 400, .height = 800, .avail_width = 400, .avail_height = 780, .color_depth = 24, .pixel_depth = 24, .device_pixel_ratio = 2, .orientation = .portrait_primary, .orientation_angle = 0 } });
    try page.until("color('s') === 'rgb(4, 0, 0)'");
}

test "bst598: a child navigable's media values follow its container's size" {
    const page = try Page.open(
        \\<!doctype html><body style="margin:0">
        \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><style>@media (min-width: 350px) { #c { color: rgb(9, 0, 0) } }</style><div id=c></div>"></iframe>
        \\<script>globalThis.f = document.getElementById('f');</script>
    );
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('c') !== null");
    try page.expectEval("f.contentWindow.getComputedStyle(f.contentDocument.getElementById('c')).color", "rgb(0, 0, 0)");
    try page.run("f.style.width = '400px'");
    try page.expectEval("f.contentWindow.getComputedStyle(f.contentDocument.getElementById('c')).color", "rgb(9, 0, 0)");
}

test "bst598: a platform user preference change read before its event's task runs answers the new value" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openPage();
    defer page.close();
    const bp = try page.bp();
    // The platform answers the new preferences; its event has not been
    // posted, so no task ran. The next read builds the values again (the
    // stamp reads the preferences) and the Debug comparison stays silent.
    platform.adapter.setUserPreferences(bp, .{ .color_scheme = .dark });
    try page.expectEval("color('d')", "rgb(2, 0, 0)");
    platform.adapter.setUserPreferences(bp, .{});
    try page.expectEval("color('d')", "rgb(0, 0, 0)");
}

test "bst598: a platform screen change read before its event's task runs answers the new value" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openPage();
    defer page.close();
    const bp = try page.bp();
    platform.adapter.setScreenInfo(bp, .{ .width = 400, .height = 800, .avail_width = 400, .avail_height = 780, .color_depth = 24, .pixel_depth = 24, .device_pixel_ratio = 2, .orientation = .portrait_primary, .orientation_angle = 0 });
    try page.expectEval("color('s')", "rgb(4, 0, 0)");
    platform.adapter.setScreenInfo(bp, null);
    try page.expectEval("color('s')", "rgb(0, 0, 0)");
}
