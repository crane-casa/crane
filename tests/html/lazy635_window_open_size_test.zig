//! A top-level traversable that window.open makes takes its opener's window
//! size when its features ask none ([ruling lazy635-31]): HTML "window open
//! steps" step 15.2, CSSOM View "set up browsing context features", leaves
//! a window's size with no width or height feature to the user agent, and
//! Chrome, Firefox and Safari open such a window as a tab of the opener's
//! browser window - its size (html/browsers/the-window-object/
//! noopener-noreferrer-sizing.window.js). A `popup` window keeps the
//! default size, and a width or height feature still decides.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

fn expectEval(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
    try testing.expectEqualStrings(expected, got);
}

fn until(browser: *Browser, condition: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const got = try context.evaluateScriptToString(condition, testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

fn newTabTakesTheOpenersSize() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://lazy635.test/opener.html" });
    // The opener's window: 800x600, set as a host sets it (CDP
    // Browser.setWindowBounds), as the WPT runner sizes its test window.
    const tab = browser.hostTraversableId() orelse return error.NoTab;
    try browser_mod.viewport.setWindowBounds(browser.scope, tab, .{ .width = 800, .height = 600 });
    try expectEval(browser, "[innerWidth, innerHeight].join()", "800,600");
    // No features: a tab of the opener's window, its size.
    try expectEval(browser, "(() => { const w = window.open('about:blank'); return [w.innerWidth, w.innerHeight].join(); })()", "800,600");
    // noopener: the same, read through a channel (no WindowProxy is returned).
    try context.runScript(
        \\globalThis.sizes = [];
        \\const channel = new BroadcastChannel('lazy635-size');
        \\channel.onmessage = e => sizes.push(e.data);
        \\window.open(URL.createObjectURL(new Blob(["<script>new BroadcastChannel('lazy635-size').postMessage(innerWidth + ',' + innerHeight)</" + "script>"], { type: 'text/html' })), '', 'noopener');
    );
    try until(browser, "sizes.length === 1");
    try expectEval(browser, "sizes[0]", "800,600");
    // A width and height feature decide.
    try expectEval(browser, "(() => { const w = window.open('about:blank', '', 'width=300,height=200'); return [w.innerWidth, w.innerHeight].join(); })()", "300,200");
    // A popup keeps the default size.
    try expectEval(browser, "(() => { const w = window.open('about:blank', '', 'popup'); return String(w.innerWidth !== 800 || w.innerHeight !== 600); })()", "true");
}

test "a window.open tab with no size features takes its opener's window size; a popup and width/height features keep their own" {
    try onFreshThread(newTabTakesTheOpenersSize);
}
