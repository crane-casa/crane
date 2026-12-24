//! A page's signals of AbortSignal.any(), let go of and collected around (GitHub #820): one that follows a timeout, which nothing but its timer
//! keeps; one that a frame made of the page's signal; and a fetch's and a listener's, which end with what they were for.
//!
//! tests/v8/str652_composite_signal_test.zig has the rule itself, both sides of it, with no event loop.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const engine = @import("engine");

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                self.failure = err;
            };
        }
    };
    var body_run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&body_run});
    thread.join();
    if (body_run.failure) |err| {
        std.debug.print("failed with {s}\n", .{@errorName(err)});
        return err;
    }
}

fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><title>str652</title><body>", .{ .base_url = "http://example.test/str652" });
    return browser;
}

fn run(browser: *browser_mod.Browser, source: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(source);
    for (0..3) |_| _ = try browser.runEventLoopBlocking(5);
}

fn collect(browser: *browser_mod.Browser) !void {
    for (0..4) |_| try run(browser, "TestUtils.gc(); TestUtils.gc();");
}

/// The page's string `expression`, once it is `want`, or as it stays.
fn expectSoon(browser: *browser_mod.Browser, expression: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on(expression)) {
        const answer = try page.evaluateScriptToString(expression, testing.allocator);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, want)) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    const answer = try page.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

fn nativeContexts(browser: *browser_mod.Browser) !usize {
    const agent = browser.getAgent() orelse return error.NoAgent;
    return engine.heapStatistics(agent).realm_count;
}

fn followsATimeout() !void {
    const browser = try openPage();
    defer browser.deinit();
    // The timer is far enough away for the collections to come first; they are made in the tasks before it.
    try run(browser,
        \\globalThis.told = [];
        \\AbortSignal.any([AbortSignal.timeout(300), new AbortController().signal]).addEventListener('abort', (e) => told.push(e.target.reason.name));
    );
    try collect(browser);
    try expectSoon(browser, "told.join()", "TimeoutError");
}

test "a signal of any() that follows a timeout hears of it, with nothing of either kept" {
    try onFreshThread(followsATimeout);
}

fn ofAFrame() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser, "globalThis.told = [];");
    try collect(browser);
    const before = try nativeContexts(browser);
    // The frame's signal follows the page's, and goes with the page's controller, not with the page.
    try run(browser, "globalThis.a = new AbortController(); globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
    try run(browser, "frame.contentWindow.eval(\"AbortSignal.any([parent.a.signal]).addEventListener('abort', () => parent.told.push('the frame'));\");");
    try collect(browser);
    try run(browser, "a.abort();");
    try expectSoon(browser, "told.join()", "the frame");
    try run(browser, "globalThis.a = new AbortController(); frame.contentWindow.eval(\"AbortSignal.any([parent.a.signal]).addEventListener('abort', () => {});\");");
    try run(browser, "frame.remove(); globalThis.frame = null; globalThis.a = null;");
    try collect(browser);
    try testing.expectEqual(before, try nativeContexts(browser));
}

test "a frame's signal of any() hears the page's, and the frame's realm goes with the page's controller" {
    try onFreshThread(ofAFrame);
}
