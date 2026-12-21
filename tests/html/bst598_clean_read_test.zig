//! A geometry read of a document whose layout is current takes the kept
//! layout with no revision read (GitHub #585): the renderer keeps a clean
//! bit that every report clears, and compares only the inputs no report
//! names (protocol 6.9 LayoutSource.pulledInputs). These tests pin that the
//! fast path engages on reads with nothing changed (Layout.clean_reads),
//! that a read after each kind of change does NOT take it and answers the
//! new layout, and that a writer which moves an input without telling the
//! layout is caught by the Debug check of every clean read.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const dom = @import("dom");
const platform = @import("platform");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/clean.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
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

    fn cleanReads(self: Page) !u64 {
        return platform.adapter.layoutCleanReads(try self.bp());
    }

    /// `change`, then `read` (one geometry read): it answers `want` and is
    /// not a clean read; the same read again, with nothing changed, is one.
    fn expectChangeReaches(self: Page, change: []const u8, read: []const u8, want: []const u8) !void {
        if (change.len > 0) try self.run(change);
        try self.expectReadAfterChange(read, want, 1);
    }

    /// `read` makes `reads` geometry reads of one document: after a change
    /// the first of them is not a clean read (the others are), and the same
    /// reads again are all clean.
    fn expectReadAfterChange(self: Page, read: []const u8, want: []const u8, reads: u64) !void {
        const before = try self.cleanReads();
        try self.expectEval(read, want);
        try testing.expectEqual(before + reads - 1, try self.cleanReads());
        try self.expectEval(read, want);
        try testing.expectEqual(before + 2 * reads - 1, try self.cleanReads());
    }
};

const inputs_page =
    \\<!doctype html><html><head><style>
    \\body { margin: 0 }
    \\div { height: 10px }
    \\#b { width: 100px }
    \\#p { width: 50% }
    \\#m { width: 60px }
    \\@media (max-width: 300px) { #m { width: 20px } }
    \\#d { width: 70px }
    \\@media (prefers-color-scheme: dark) { #d { width: 30px } }
    \\#w { width: 80px }
    \\@media (max-device-width: 500px) { #w { width: 40px } }
    \\#e { width: 10px; padding-left: env(safe-area-inset-left, 0px) }
    \\</style></head><body>
    \\<div id=b></div><div id=p></div><div id=m></div><div id=d></div><div id=w></div><div id=e></div>
    \\<script>for (const id of ['b', 'p', 'm', 'd', 'w', 'e']) globalThis[id] = document.getElementById(id);</script>
    \\</body></html>
;

fn openInputs() !Page {
    const page = try Page.open(inputs_page);
    errdefer page.close();
    try page.resize(1000, 600);
    try page.expectEval("[b.offsetWidth, p.offsetWidth, m.offsetWidth, d.offsetWidth, w.offsetWidth, e.offsetWidth].join()", "100,500,60,70,80,10");
    return page;
}

test "bst598: reads with nothing changed are answered from the kept layout with no revision read - the fast path engaged" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openInputs();
    defer page.close();
    const bp = try page.bp();
    const passes = platform.adapter.layoutPasses(bp);
    const before = try page.cleanReads();
    try page.expectEval("let k = 0; for (let i = 0; i < 100; i++) k += b.offsetWidth + p.clientWidth; String(k)", "60000");
    try testing.expect(try page.cleanReads() >= before + 199);
    try testing.expectEqual(passes, platform.adapter.layoutPasses(bp));
}

test "bst598: a read after each input of the layout moves is not answered clean, and answers the new layout" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openInputs();
    defer page.close();
    const bp = try page.bp();
    // The window's size, and a media query that flips with it.
    try page.resize(280, 600);
    try page.expectReadAfterChange("[p.offsetWidth, m.offsetWidth].join()", "140,20", 2);
    try page.resize(1000, 600);
    try page.expectReadAfterChange("[p.offsetWidth, m.offsetWidth].join()", "500,60", 2);
    // Style sheets: added, disabled, enabled, a rule inserted, removed; an
    // adopted one.
    try page.expectChangeReaches("globalThis.s = document.createElement('style'); s.textContent = '#b { width: 111px }'; document.head.appendChild(s)", "String(b.offsetWidth)", "111");
    try page.expectChangeReaches("s.sheet.disabled = true", "String(b.offsetWidth)", "100");
    try page.expectChangeReaches("s.sheet.disabled = false", "String(b.offsetWidth)", "111");
    try page.expectChangeReaches("s.sheet.insertRule('#b { width: 122px }', 1)", "String(b.offsetWidth)", "122");
    try page.expectChangeReaches("s.remove()", "String(b.offsetWidth)", "100");
    try page.expectChangeReaches("globalThis.c = new CSSStyleSheet(); c.replaceSync('#b { width: 133px }'); document.adoptedStyleSheets = [c]", "String(b.offsetWidth)", "133");
    try page.expectChangeReaches("document.adoptedStyleSheets = []", "String(b.offsetWidth)", "100");
    // A style attribute, a class, a text change.
    try page.expectChangeReaches("b.style.width = '144px'", "String(b.offsetWidth)", "144");
    try page.expectChangeReaches("b.removeAttribute('style')", "String(b.offsetWidth)", "100");
    try page.expectChangeReaches("document.styleSheets[0].insertRule('#b.x { width: 155px }', 0); b.offsetWidth; b.className = 'x'", "String(b.offsetWidth)", "155");
    // A CSS environment variable of the platform's.
    try platform.adapter.setCssEnvironmentVariable(bp, 0, .safe_area_inset_left, 0, 0, 40);
    try page.expectReadAfterChange("String(e.offsetWidth)", "50", 1);
    try platform.adapter.setCssEnvironmentVariable(bp, 0, .safe_area_inset_left, 0, 0, null);
    try page.expectReadAfterChange("String(e.offsetWidth)", "10", 1);
    // The host's emulated media, screen and their clear when the session
    // goes (HostOverrides.layout_revision).
    const top = try page.top();
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try page.expectReadAfterChange("String(d.offsetWidth)", "30", 1);
    top.host_overrides.setScreen(1, .{ .width = 390, .height = 844, .device_pixel_ratio = 3, .orientation = .{ .type = .portrait_primary, .angle = 0 } });
    try page.expectReadAfterChange("String(w.offsetWidth)", "40", 1);
    top.host_overrides.clearOwnedBy(testing.allocator, 1);
    try page.expectReadAfterChange("[d.offsetWidth, w.offsetWidth].join()", "70,80", 2);
}

/// An iframe 300 px wide whose document holds a box as wide as its viewport.
const frame_page =
    \\<!doctype html><body style="margin:0">
    \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><style>body{margin:0} #c{height:5px} @media (min-width: 350px) { #c { width: 50% } }</style><div id=c></div>"></iframe>
    \\<script>globalThis.f = document.getElementById('f');</script>
;

test "bst598: an iframe's container resized - a pass of its parent - makes the child's next read compare its revision, and answer its new viewport" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(frame_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('c') !== null");
    const bp = try page.bp();
    try page.expectEval("f.contentWindow.eval(\"String(document.getElementById('c').offsetWidth)\")", "300");
    try page.expectEval("f.contentWindow.eval(\"String(document.getElementById('c').offsetWidth)\")", "300");
    const passes = platform.adapter.layoutPasses(bp);
    // The parent's write: the child's viewport moves with the parent's next
    // pass, which the child's read makes; then the child lays out again.
    try page.run("f.style.width = '400px'");
    try page.expectEval("f.contentWindow.eval(\"String(document.getElementById('c').offsetWidth)\")", "200");
    try testing.expect(platform.adapter.layoutPasses(bp) >= passes + 2);
    // Read from the parent: the child's layout, current again.
    const clean = try page.cleanReads();
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "200");
    try testing.expect(try page.cleanReads() > clean);
    // The child's write, read from the parent.
    try page.run("f.contentWindow.eval(\"document.getElementById('c').style.width = '123px'\")");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "123");
}

test "bst598: a writer that moves an input without telling the layout is caught by the Debug check of a clean read" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try openInputs();
    defer page.close();
    const bp = try page.bp();
    const was = platform.adapter.setLayoutCleanCheck(bp, .count);
    defer _ = platform.adapter.setLayoutCleanCheck(bp, was);
    try page.expectEval("String(e.offsetWidth)", "10");
    const stale = platform.adapter.layoutStaleCleanReads(bp);
    // The environment moves and nobody tells the layout: the read finds it
    // clean, the check finds the revision moved, and the read lays out as
    // the revision says.
    try platform.adapter.setCssEnvironmentVariableUntold(bp, 0, .safe_area_inset_left, 0, 0, 40);
    try page.expectEval("String(e.offsetWidth)", "50");
    try testing.expectEqual(stale + 1, platform.adapter.layoutStaleCleanReads(bp));
    try platform.adapter.setCssEnvironmentVariable(bp, 0, .safe_area_inset_left, 0, 0, null);
}

test "bst598: a viewport writer that does not move the Browser's layout inputs is caught by the Debug check of a clean read" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try openInputs();
    defer page.close();
    const bp = try page.bp();
    const was = platform.adapter.setLayoutCleanCheck(bp, .count);
    defer _ = platform.adapter.setLayoutCleanCheck(bp, was);
    try page.expectEval("String(p.offsetWidth)", "500");
    try page.expectEval("String(p.offsetWidth)", "500");
    const stale = platform.adapter.layoutStaleCleanReads(bp);
    // The viewport written past its writers (browser.viewport's `changed`,
    // BrowsingContext.layoutInputsMoved): the read finds the layout clean,
    // the check finds the revision moved, and the read lays out as the
    // revision says.
    const top = try page.top();
    top.viewport = .{ .width = 400, .height = 600 };
    try page.expectEval("String(p.offsetWidth)", "200");
    try testing.expectEqual(stale + 1, platform.adapter.layoutStaleCleanReads(bp));
}
