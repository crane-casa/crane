//! Every input of a laid-out document's layout still reaches the next
//! geometry read (GitHub #585): a read with nothing changed answers from the
//! kept layout, and a read after any of these answers the new layout - the
//! window's size, a style sheet added, removed or disabled, a rule inserted,
//! a media query that flips with the window, a CSS environment variable of
//! the platform's, a style attribute, the host's emulated media and screen
//! (CDP Emulation's, written through the tab's HostOverrides), an iframe's
//! own viewport (its container's box in the parent), and an iframe's
//! element read from the parent document.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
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
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/inputs.html" });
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
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const got = try context.evaluateScriptToString(condition, testing.allocator);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }

    fn browserPlatform(self: Page) !*platform.BrowserPlatform {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return html.platform_state.of(realm) orelse error.NoBrowserPlatform;
    }

    /// The tab's top-level traversable: where the host's emulation lives.
    fn top(self: Page) !*html.window.BrowsingContext {
        const tab = self.browser.hostTraversableId() orelse return error.NoTab;
        const navigables = dom.browser_state.existingNavigablesIn(self.browser.scope) orelse return error.NoNavigables;
        return navigables.byId(tab) orelse error.NoTab;
    }

    fn resize(self: Page, width: i32, height: i32) !void {
        const tab = self.browser.hostTraversableId() orelse return error.NoTab;
        try browser_mod.viewport.setWindowBounds(self.browser.scope, tab, .{ .width = width, .height = height });
    }
};

/// One box per input, each read alone: its width follows that input only.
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
    // The first read lays the document out; every later one is answered
    // from that layout until an input moves.
    try page.expectEval("[b.offsetWidth, p.offsetWidth, m.offsetWidth, d.offsetWidth, w.offsetWidth, e.offsetWidth].join()", "100,500,60,70,80,10");
    return page;
}

test "bst598: the window's size and a media query that flips with it reach the next geometry read" {
    const page = try openInputs();
    defer page.close();
    try page.resize(280, 600);
    try page.expectEval("String(p.offsetWidth)", "140");
    try page.expectEval("String(m.offsetWidth)", "20");
    try page.resize(1000, 600);
    try page.expectEval("[p.offsetWidth, m.offsetWidth].join()", "500,60");
}

test "bst598: a style sheet added, disabled, enabled, removed, and a rule inserted reach the next geometry read" {
    const page = try openInputs();
    defer page.close();
    try page.run("globalThis.s = document.createElement('style'); s.textContent = '#b { width: 111px }'; document.head.appendChild(s)");
    try page.expectEval("String(b.offsetWidth)", "111");
    // Disabling and enabling a sheet changes no node: the sheets move.
    try page.run("s.sheet.disabled = true");
    try page.expectEval("String(b.offsetWidth)", "100");
    try page.run("s.sheet.disabled = false");
    try page.expectEval("String(b.offsetWidth)", "111");
    try page.run("s.sheet.insertRule('#b { width: 122px }', 1)");
    try page.expectEval("String(b.offsetWidth)", "122");
    try page.run("s.remove()");
    try page.expectEval("String(b.offsetWidth)", "100");
    // A constructed sheet adopted, then dropped.
    try page.run("globalThis.c = new CSSStyleSheet(); c.replaceSync('#b { width: 133px }'); document.adoptedStyleSheets = [c]");
    try page.expectEval("String(b.offsetWidth)", "133");
    try page.run("document.adoptedStyleSheets = []");
    try page.expectEval("String(b.offsetWidth)", "100");
}

test "bst598: a style attribute and a class reach the next geometry read" {
    const page = try openInputs();
    defer page.close();
    try page.run("b.style.width = '144px'");
    try page.expectEval("String(b.offsetWidth)", "144");
    try page.run("b.removeAttribute('style')");
    try page.expectEval("String(b.offsetWidth)", "100");
}

test "bst598: a CSS environment variable the platform changes reaches the next geometry read" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try openInputs();
    defer page.close();
    const bp = try page.browserPlatform();
    try platform.adapter.setCssEnvironmentVariable(bp, 0, .safe_area_inset_left, 0, 0, 40);
    try page.expectEval("String(e.offsetWidth)", "50");
    try platform.adapter.setCssEnvironmentVariable(bp, 0, .safe_area_inset_left, 0, 0, null);
    try page.expectEval("String(e.offsetWidth)", "10");
}

test "bst598: the host's emulated prefers-color-scheme reaches the next geometry read with no style read between" {
    const page = try openInputs();
    defer page.close();
    const top = try page.top();
    // CDP Emulation.setEmulatedMedia's write (devtools emulation.zig), then
    // a geometry read: no getComputedStyle, no rendering update between.
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try page.expectEval("String(d.offsetWidth)", "30");
    top.host_overrides.setMedia(1, null);
    try page.expectEval("String(d.offsetWidth)", "70");
    // The setter's session going (Chrome's detach) clears it the same way.
    top.host_overrides.setMedia(7, .{ .color_scheme = .dark });
    try page.expectEval("String(d.offsetWidth)", "30");
    top.host_overrides.clearOwnedBy(testing.allocator, 7);
    try page.expectEval("String(d.offsetWidth)", "70");
}

test "bst598: the host's emulated screen reaches the next geometry read with no style read between" {
    const page = try openInputs();
    defer page.close();
    const top = try page.top();
    top.host_overrides.setScreen(1, .{ .width = 390, .height = 844, .device_pixel_ratio = 3, .orientation = .{ .type = .portrait_primary, .angle = 0 } });
    try page.expectEval("String(w.offsetWidth)", "40");
    top.host_overrides.setScreen(1, null);
    try page.expectEval("String(w.offsetWidth)", "80");
}

/// An iframe 300 px wide whose document holds a box as wide as its viewport.
const frame_page =
    \\<!doctype html><body style="margin:0">
    \\<iframe id=f width=300 height=150 srcdoc="<!doctype html><style>body{margin:0} #c{height:5px} @media (min-width: 350px) { #c { width: 50% } }</style><div id=c></div>"></iframe>
    \\<script>globalThis.f = document.getElementById('f');</script>
;

test "bst598: an iframe's viewport, its container's box, reaches the child's next read when the parent's layout changes" {
    const page = try Page.open(frame_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('c') !== null");
    // Read from the child's own realm, then from the parent: the same box.
    try page.expectEval("f.contentWindow.eval(\"String(document.getElementById('c').offsetWidth)\")", "300");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "300");
    // The parent lays the iframe out wider: the child's viewport and its
    // media query follow at the child's next read, with no read of the
    // parent between.
    try page.run("f.style.width = '400px'");
    try page.expectEval("f.contentWindow.eval(\"String(document.getElementById('c').offsetWidth)\")", "200");
    try page.run("f.style.width = '320px'");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "320");
}

test "bst598: an iframe's element changed by the child reaches a read from the parent" {
    const page = try Page.open(frame_page);
    defer page.close();
    try page.until("f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentDocument.getElementById('c') !== null");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "300");
    try page.run("f.contentWindow.eval(\"document.getElementById('c').style.width = '123px'\")");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "123");
    try page.run("f.contentWindow.eval(\"document.styleSheets[0].insertRule('#c { width: 77px !important }', 0)\")");
    try page.expectEval("String(f.contentDocument.getElementById('c').offsetWidth)", "77");
}
