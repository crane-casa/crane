//! What native code hands to script is kept for the native frame that handed
//! it out, and no longer (GitHub #604, lane wedge1, [ruling wedge1-2]): a
//! frame's keep ends with the frame, so it can never keep a removed frame's
//! realm - or its document - alive past the task that removed it.
//!
//! Each case removes iframes from inside a native dispatch of their own
//! Window's message event: the event is of the iframe's realm, and its
//! listener - one of the parent's and one of the iframe's own - takes the
//! iframe out of the document while the dispatch still holds the event. Once
//! the task is over and the collector has run, the agent's native contexts
//! (engine.heapStatistics: V8's number_of_native_contexts, this Browser's
//! own) are back to what they were before the iframes were made.
//!
//! Each test runs on a thread of its own: it starts a Browser, and tests/html
//! is one process.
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
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| {
        std.debug.print("failed with {s}\n", .{@errorName(err)});
        return err;
    }
}

fn until(browser: *browser_mod.Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const page = browser.current_context orelse return error.NoPage;
        const result = try page.evaluateScriptToString(condition, testing.allocator);
        defer testing.allocator.free(result);
        if (std.mem.eql(u8, result, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    std.debug.print("never true: {s}\n", .{condition});
    return error.ConditionNeverMet;
}

/// Collect, and let the tasks a collection queues run - a detached realm's
/// end - a few times over.
fn collect(browser: *browser_mod.Browser) !void {
    for (0..6) |_| {
        const page = browser.current_context orelse return error.NoPage;
        try page.runScript("TestUtils.gc(); TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn realmCount(browser: *browser_mod.Browser) !usize {
    const agent = browser.getAgent() orelse return error.NoAgent;
    return engine.heapStatistics(agent).realm_count;
}

fn openHost() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><title>host</title><body>", .{ .base_url = "http://example.test/host" });
    try until(browser, "document.readyState === 'complete'");
    return browser;
}

const n = 6;

/// Whose listener removes the iframe.
const Remover = enum { parent_listener, own_listener };

/// `n` iframes, each sent a message whose listener removes it, with every
/// reference to them dropped: the native contexts go back to what they were.
fn removedInOwnDispatch(comptime remover: Remover) !void {
    const browser = try openHost();
    defer browser.deinit();
    try collect(browser);
    const before = try realmCount(browser);

    const page = browser.current_context orelse return error.NoPage;
    const listen = switch (remover) {
        // A listener of the parent's realm, on the iframe's Window.
        .parent_listener =>
        \\  w.addEventListener('message', (e) => { if (e.data !== 'go') return; removed += 1; document.getElementById(id).remove(); });
        ,
        // A listener of the iframe's own realm.
        .own_listener =>
        \\  w.eval(`addEventListener('message', (e) => { if (e.data !== 'go') return; parent.removed += 1; frameElement.remove(); })`);
        ,
    };
    try page.runScript(
        \\globalThis.removed = 0;
        \\for (let i = 0; i <
    ++ std.fmt.comptimePrint("{d}", .{n}) ++
        \\; i++) {
        \\  const id = 'f' + i;
        \\  const frame = document.createElement('iframe');
        \\  frame.id = id;
        \\  document.body.append(frame);
        \\  const w = frame.contentWindow;
        \\
    ++ listen ++
        \\
        \\  w.postMessage('go', '*');
        \\}
    );
    try until(browser, std.fmt.comptimePrint("removed === {d} && document.querySelectorAll('iframe').length === 0", .{n}));
    try collect(browser);
    try testing.expectEqual(before, try realmCount(browser));
}

test "an iframe a listener of its own message event removed leaves no native context once the task is over and the collector ran" {
    try onFreshThread(struct {
        fn run() !void {
            try removedInOwnDispatch(.own_listener);
        }
    }.run);
}

test "an iframe a parent's listener of its message event removed leaves no native context once the task is over and the collector ran" {
    try onFreshThread(struct {
        fn run() !void {
            try removedInOwnDispatch(.parent_listener);
        }
    }.run);
}
