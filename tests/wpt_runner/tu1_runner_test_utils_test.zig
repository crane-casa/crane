//! The WPT runner launches its Browser with the TestUtils switch on (GitHub
//! #601, lane tu1): WPT tests call TestUtils.gc() (common/gc.js
//! garbageCollect, test262-provider.js, Crane's own tests), and the
//! production run is the release build exactly - so the switch is the
//! Browser's run-time launch option, the BrowserConfig field crane's
//! --enable-test-utils sets, never a build of its own. As Gecko's WPT runs
//! set the pref dom.testing.testutils.enabled (testing/profiles/web-platform/
//! user.js) and Chromium's pass --js-flags=--expose-gc to the shipped Chrome
//! (blinkpy/wpt_tests/product.py DesktopProduct.additional_binary_args).
//!
//! The runner's Browser is BrowserConfig's defaults otherwise, as crane's
//! (wpt_browser.zig WptBrowser.init) - and of a Profile, as every Browser of
//! crane's default context is (GitHub #1823).

const std = @import("std");
const testing = std.testing;

const WptBrowser = @import("wpt_browser.zig").WptBrowser;
const give_up = @import("give_up");

const wpt_root = "tests/wpt";

test "the WPT runner's Browser is launched with the TestUtils switch, and its page has TestUtils" {
    const allocator = testing.allocator;
    const wb = try WptBrowser.init(allocator, wpt_root, false);
    defer wb.deinit();
    try testing.expect(wb.browser.config.enable_test_utils);
    try testing.expect(wb.browser.scope.test_utils);
    try wb.browser.navigate("about:blank", .window);
    const page = wb.browser.current_context orelse return error.NoPage;
    const kind = try page.evaluateScriptToString("typeof TestUtils.gc", allocator);
    defer allocator.free(kind);
    try testing.expectEqualStrings("function", kind);
}

test "the WPT runner's Browser is of a Profile, as the released browser's are: what the Profile owns is in a heap of its own" {
    // crane's default context has one (tools/browser_cli.zig defaultProfile), so its service workers, shared workers, caches, cookies and storage are the
    // Profile's, and what crosses from there to a page goes from one heap to another. The runner had none, and what gave a block back to the wrong heap ended
    // the released browser and no web test (GitHub #1811, #1821).
    for ([_]bool{ false, true }) |poison_freed_state| {
        const wb = try WptBrowser.init(testing.allocator, wpt_root, poison_freed_state);
        defer wb.deinit();
        const profile = wb.browser.config.profile orelse return error.NoProfile;
        try testing.expect(profile.scope != wb.browser.scope);
        if (wb.browser.scope.heap) |heap| try testing.expect(profile.scope.heap != null and profile.scope.heap != heap);
        try testing.expect(profile.scope.test_utils);
    }
}

test "the bug-finding runner's Browser (poisoned frees) is launched with the same switch" {
    const allocator = testing.allocator;
    const wb = try WptBrowser.init(allocator, wpt_root, true);
    defer wb.deinit();
    try testing.expect(wb.browser.config.enable_test_utils);
}

test "--process-per-tab: the page has no Profile, and asks the other end for what the Profile has" {
    if (comptime !@import("browser_side_end.zig").supported) return error.SkipZigTest;
    const wb = try WptBrowser.initWith(testing.allocator, wpt_root, .{ .poison_freed_state = false, .process_per_tab = true });
    defer wb.deinit();
    try testing.expectEqual(null, wb.browser.config.profile);
    try testing.expectEqual(wb.side_end.?.away, wb.browser.config.away.?);
    try testing.expect(wb.browser.config.enable_test_utils and wb.profile.scope.test_utils);
    // It runs a page, and both ends stop with it.
    try wb.browser.navigate("data:text/html,<title>asks</title>", .window);
    const page = wb.browser.current_context orelse return error.NoPage;
    const title = try page.evaluateScriptToString("document.title", testing.allocator);
    defer testing.allocator.free(title);
    try testing.expectEqualStrings("asks", title);
    // A shared worker of it is in a Browser of its own, at the end of another channel.
    try wb.browser.navigate("data:text/html,<script>w = new SharedWorker('data:text/javascript,onconnect = (e) => e.ports[0].postMessage(6 * 7)'); w.port.onmessage = (e) => { document.title = e.data; }; w.onerror = () => { document.title = 'error'; }</script>", .window);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a shared worker's word")) {
        const asking = wb.browser.current_context orelse return error.NoPage;
        const said = try asking.evaluateScriptToString("document.title", testing.allocator);
        defer testing.allocator.free(said);
        if (said.len != 0) return testing.expectEqualStrings("42", said);
        _ = try wb.browser.runEventLoopBlocking(10);
    }
    return error.NoWord;
}
