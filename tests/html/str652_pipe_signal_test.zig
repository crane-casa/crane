//! A pipe that is over before its signal's abort steps come to it (GitHub #819).
//!
//! `pipeTo()` adds an abort algorithm to its signal, which runs it when it is aborted, whatever became of the pipe:
//!
//! - "Run the abort steps" (DOM 3.3) takes a signal's algorithms and runs one after the other. A signal that times out runs them with no
//!   script on the stack, so the callback one of them runs ends with a microtask checkpoint, and there another pipe of the same signal can
//!   finish: its source errors, and its promise is rejected with that error.
//! - A page's signal outlives a frame whose pipe it was given to, and the streams of that pipe go with the frame's realm.
//!
//! Either way the algorithm still comes, and must find a pipe that is over, not one that was freed, nor streams that were.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");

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

/// The value of `expression`, a string, which the page has by then.
fn expect(browser: *browser_mod.Browser, expression: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const answer = try page.evaluateScriptToString(expression, testing.allocator);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

fn endedInsideTheWalk() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser,
        \\globalThis.told = []; globalThis.pending = true;
        \\const signal = AbortSignal.timeout(1); const later = [];
        \\const pipe = (name, sink, options) => new ReadableStream({ start(c) { later.push(c); }, cancel(e) { told.push(name + ' canceled ' + e.name); } })
        \\  .pipeTo(new WritableStream(sink), { signal, ...options }).catch((e) => told.push(name + ' failed ' + (e.name ?? e)));
        \\pipe('first', { abort(e) { told.push('first aborted ' + e.name); later[1].error('ended'); } });
        \\pipe('second', { abort(e) { told.push('second aborted ' + e); } }, { preventAbort: true });
        \\pipe('third', { abort(e) { told.push('third aborted ' + e.name); } });
        \\signal.onabort = () => { told.push('abort event'); setTimeout(() => { pending = false; }, 0); };
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("String(pending)")) {
        _ = try browser.runEventLoopBlocking(5);
        const page = browser.current_context orelse return error.NoPage;
        const pending = try page.evaluateScriptToString("String(pending)", testing.allocator);
        defer testing.allocator.free(pending);
        if (std.mem.eql(u8, pending, "false")) break;
    }
    // What each pipe did, in its own order; the pipes' among each other is the engine's to choose.
    try expect(browser, "['first', 'second', 'third', 'abort'].map((name) => told.filter((line) => line.startsWith(name)).join(', ')).join('\\n')",
        \\first aborted TimeoutError, first canceled TimeoutError, first failed TimeoutError
        \\second failed ended
        \\third aborted TimeoutError, third canceled TimeoutError, third failed TimeoutError
        \\abort event
    );
}

test "a pipe that ended inside its signal's abort steps is over when they come to it" {
    try onFreshThread(endedInsideTheWalk);
}

fn removedFramesPipes() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser, "globalThis.aborter = new AbortController(); globalThis.told = [];");
    for (0..3) |_| {
        try run(browser, "globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
        try run(browser,
            \\frame.contentWindow.eval(`
            \\  new ReadableStream({ cancel() { parent.told.push('canceled'); } }).pipeTo(new WritableStream({ abort() { parent.told.push('aborted'); } }), { signal: parent.aborter.signal });
            \\  new ReadableStream({ pull(c) { c.enqueue('x'); } }).pipeTo(new WritableStream({ write() { return new Promise(() => {}); } }), { signal: parent.aborter.signal });
            \\`);
        );
        try run(browser, "frame.remove(); globalThis.frame = null;");
    }
    for (0..6) |_| try run(browser, "TestUtils.gc(); TestUtils.gc();");
    try run(browser, "new ReadableStream().pipeTo(new WritableStream({ abort() { told.push('the page aborted'); } }), { signal: aborter.signal }).catch(() => {}); aborter.abort();");
    try expect(browser, "told.join()", "the page aborted");
}

test "a page's signal finds the pipes of a removed frame gone with its realm" {
    try onFreshThread(removedFramesPipes);
}
