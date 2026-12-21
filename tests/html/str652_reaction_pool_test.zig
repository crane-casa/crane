//! A realm's pool of native promise reaction functions (lane str652, GitHub
//! #652, batch B1b) keeps them WEAKLY: a frame whose realm pooled functions
//! - its streams ran reactions that settled - is collected once removed, as
//! one that pooled none. A strong pool would keep the realm alive: a handle
//! to any of its objects reaches its native context.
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
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| {
        std.debug.print("failed with {s}\n", .{@errorName(err)});
        return err;
    }
}

fn page(browser: *browser_mod.Browser) !*browser_mod.Context {
    return browser.current_context orelse error.NoPage;
}

fn read(browser: *browser_mod.Browser, expression: []const u8) ![]u8 {
    return (try page(browser)).evaluateScriptToString(expression, testing.allocator);
}

fn until(browser: *browser_mod.Browser, condition: []const u8, report: []const u8, ms: usize) !void {
    var waited: usize = 0;
    while (waited < ms) : (waited += 10) {
        const result = try read(browser, condition);
        defer testing.allocator.free(result);
        if (std.mem.eql(u8, result, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    const state = try read(browser, report);
    defer testing.allocator.free(state);
    std.debug.print("never true: {s} ({s})\n", .{ condition, state });
    return error.ConditionNeverMet;
}

fn collect(browser: *browser_mod.Browser) !void {
    for (0..6) |_| {
        try (try page(browser)).runScript("TestUtils.gc(); TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    try (try page(browser)).loadHTML("<!doctype html><title>str652</title><body>", .{ .base_url = "http://example.test/str652" });
    try until(browser, "document.readyState === 'complete'", "document.readyState", 5_000);
    return browser;
}

fn nativeContexts(browser: *browser_mod.Browser) !usize {
    const agent = browser.getAgent() orelse return error.NoAgent;
    return engine.heapStatistics(agent).realm_count;
}

/// One frame per round: made, its realm's streams piped to their end when
/// `pipe` (each chunk a pull, a write and their reactions, settled - so the
/// frame's realm pools reaction functions), then removed and every
/// reference to it dropped.
fn frameRounds(browser: *browser_mod.Browser, comptime pipe: bool, rounds: usize) !void {
    const p = try page(browser);
    for (0..rounds) |_| {
        try p.runScript("globalThis.done = false; globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
        if (pipe) {
            try p.runScript(
                \\frame.contentWindow.eval(`
                \\  let next = 0, total = 0;
                \\  const source = new ReadableStream({ pull(c) { c.enqueue(next++); if (next === 64) c.close(); } });
                \\  source.pipeTo(new WritableStream({ write(v) { total += v; } })).then(() => { parent.done = total === 64 * 63 / 2; });
                \\`);
            );
            try until(browser, "done === true", "done", 5_000);
        }
        try p.runScript("frame.remove(); globalThis.frame = null;");
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn frameRealmCollected(comptime pipe: bool) !void {
    const browser = try openPage();
    defer browser.deinit();
    try frameRounds(browser, pipe, 1);
    try collect(browser);
    const before = try nativeContexts(browser);
    try frameRounds(browser, pipe, 3);
    try collect(browser);
    const after = try nativeContexts(browser);
    std.debug.print("3 frames (pipe {}): native contexts {d} -> {d}\n", .{ pipe, before, after });
    try testing.expectEqual(before, after);
}

test "removed frames leave no native context (the control)" {
    try onFreshThread(struct {
        fn body() !void {
            try frameRealmCollected(false);
        }
    }.body);
}

test "a removed frame whose realm pooled reaction functions leaves no native context: the pool roots no realm" {
    try onFreshThread(struct {
        fn body() !void {
            try frameRealmCollected(true);
        }
    }.body);
}
