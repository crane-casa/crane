//! A removed frame's waiting reads (lane str652, GitHub #652): a read, a read
//! into a view and an iterator's next() that nothing will answer keep nothing
//! of the frame's realm, and what they do when its controller goes on, kept by
//! another realm, is what they did when each held its promise by handles of
//! its own.
//!
//! A strong handle to any object of a realm keeps the realm, and with it the
//! page the frame showed (tests/html/leak2_detached_streams_realm_test.zig has
//! the popups). Counted: V8's native contexts, after collections.
//!
//! Each test runs on a thread of its own: it starts a Browser, and tests/html
//! is one process.
const std = @import("std");
const testing = std.testing;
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
    for (0..6) |_| {
        const page = browser.current_context orelse return error.NoPage;
        try page.runScript("TestUtils.gc(); TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn expect(browser: *browser_mod.Browser, expression: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const answer = try page.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

fn nativeContexts(browser: *browser_mod.Browser) !usize {
    const agent = browser.getAgent() orelse return error.NoAgent;
    return engine.heapStatistics(agent).realm_count;
}

/// A frame whose own script leaves a read, a read into a view and a next()
/// waiting, each with a reaction that reaches its reader; then removed, and
/// every reference to it dropped.
fn removeWaitingFrame(browser: *browser_mod.Browser) !void {
    try run(browser, "globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
    try run(browser,
        \\frame.contentWindow.eval(`
        \\  globalThis.reader = new ReadableStream().getReader();
        \\  globalThis.byob = new ReadableStream({ type: 'bytes' }).getReader({ mode: 'byob' });
        \\  globalThis.it = new ReadableStream().values();
        \\  for (let i = 0; i < 3; i++) reader.read().then(() => reader);
        \\  byob.read(new Uint8Array(8)).then(() => byob);
        \\  it.next().then(() => it);
        \\`);
    );
    try run(browser, "frame.remove(); globalThis.frame = null;");
}

fn removedFrames() !void {
    const browser = try openPage();
    defer browser.deinit();
    try removeWaitingFrame(browser);
    try collect(browser);
    const before = try nativeContexts(browser);
    for (0..3) |_| try removeWaitingFrame(browser);
    try collect(browser);
    try testing.expectEqual(before, try nativeContexts(browser));
}

test "removed frames whose reads still wait leave no native context" {
    try onFreshThread(removedFrames);
}

/// The page keeps the controllers of a removed frame's streams, and goes on.
fn answeredAfterRemoval() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser,
        \\globalThis.told = []; globalThis.kept = {};
        \\globalThis.frame = document.createElement('iframe'); document.body.append(frame);
        \\frame.contentWindow.eval(`
        \\  const { told, kept } = parent;
        \\  const reader = new ReadableStream({ start(c) { kept.ctl = c; } }).getReader();
        \\  const byob = new ReadableStream({ type: 'bytes', start(c) { kept.bytes = c; } }).getReader({ mode: 'byob' });
        \\  reader.read().then((r) => told.push('the frame heard ' + r.value));
        \\  kept.reads = [reader.read(), reader.read(), byob.read(new Uint8Array(1))];
        \\`);
        \\kept.reads.forEach((p, i) => p.then((r) => told.push('the page heard ' + i + ' ' + r.value + ' ' + r.done), (e) => told.push('the page heard ' + i + ' ' + e)));
        \\frame.remove(); globalThis.frame = null;
    );
    try collect(browser);
    try run(browser, "kept.ctl.enqueue('one'); kept.ctl.enqueue('two'); kept.ctl.close(); kept.bytes.enqueue(new Uint8Array([3]));");
    try collect(browser);
    // The frame's own reaction runs too, whatever became of its document (WPT promise-job-detached-iframe.html).
    try expect(browser, "told.join('\\n')",
        \\the frame heard one
        \\the page heard 0 two false
        \\the page heard 1 undefined true
        \\the page heard 2 3 false
    );
    const before = try nativeContexts(browser);
    try run(browser, "globalThis.kept = null;");
    try collect(browser);
    try testing.expectEqual(before - 1, try nativeContexts(browser));
}

test "a removed frame's waiting reads are answered while the page keeps its controllers, and its realm goes when the page lets go" {
    try onFreshThread(answeredAfterRemoval);
}
