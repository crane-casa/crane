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

fn page(browser: *browser_mod.Browser) !*browser_mod.Context {
    return browser.current_context orelse error.NoPage;
}

fn read(browser: *browser_mod.Browser, expression: []const u8) ![]u8 {
    return (try page(browser)).evaluateScriptToString(expression, testing.allocator);
}

fn until(browser: *browser_mod.Browser, condition: []const u8, report: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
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
    try until(browser, "document.readyState === 'complete'", "document.readyState");
    return browser;
}

fn nativeContexts(browser: *browser_mod.Browser) !usize {
    const agent = browser.getAgent() orelse return error.NoAgent;
    return engine.heapStatistics(agent).realm_count;
}

/// One of the engine's diagnostic counters (engine.diagnosticCounters) on
/// the current agent - the B1b pool's, here.
fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("no diagnostic counter {s}\n", .{name});
    return error.NoSuchCounter;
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
            try until(browser, "done === true", "done");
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

/// gc_bench's row 6 at its scale (2,000 pipes, each a pull through an
/// identity TransformStream into a WritableStream, every step a reaction), in
/// a frame: its realm's pool holds at most its cap while the frame lives, and
/// the frame's removal lets every pooled holder of its realm go - counted
/// directly (reaction_pool_live), and the realm itself collected.
fn frameAtScale() !void {
    const browser = try openPage();
    defer browser.deinit();
    try collect(browser);
    const contexts_before = try nativeContexts(browser);
    const live_before = try counter("reaction_pool_live");
    const released_before = try counter("reaction_pool_released");
    const p = try page(browser);
    try p.runScript("globalThis.done = false; globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
    // (The pull is an async function: its promise is script's, and what it leads to a function of the engine's.)
    try p.runScript(
        \\frame.contentWindow.eval(`
        \\  (async () => {
        \\    for (let k = 0; k < 2000; k++) {
        \\      let i = 0;
        \\      await new ReadableStream({ async pull(c) { c.enqueue(i++); if (i === 4) c.close(); } })
        \\        .pipeThrough(new TransformStream()).pipeTo(new WritableStream());
        \\    }
        \\    parent.done = true;
        \\  })();
        \\`);
    );
    try until(browser, "done === true", "done");
    _ = try browser.runEventLoopBlocking(20);
    const live_with_frame = try counter("reaction_pool_live");
    const made = try counter("reaction_functions_made");
    const rearmed = try counter("reactions_rearmed");
    std.debug.print("2,000 pipes in a frame: pool live {d} -> {d}; functions made {d}, re-armed {d}\n", .{ live_before, live_with_frame, made, rearmed });
    // The frame's realm pooled functions, and no more than its cap.
    try testing.expect(live_with_frame > live_before);
    try testing.expect(live_with_frame - live_before <= 16);
    // Re-arming carried the run: far more reactions re-armed than made.
    try testing.expect(rearmed > 10 * made);
    try p.runScript("frame.remove(); globalThis.frame = null;");
    _ = try browser.runEventLoopBlocking(20);
    try collect(browser);
    const live_after = try counter("reaction_pool_live");
    const released = (try counter("reaction_pool_released")) - released_before;
    const contexts_after = try nativeContexts(browser);
    std.debug.print("frame removed: pool live {d}, released {d}, native contexts {d} -> {d}\n", .{ live_after, released, contexts_before, contexts_after });
    // Its realm's end drained its pool: back to the page's own.
    try testing.expectEqual(live_before, live_after);
    try testing.expect(released >= live_with_frame - live_before);
    try testing.expectEqual(contexts_before, contexts_after);
}

test "gc_bench row 6 at scale in a frame: its realm's pool stays within its cap, and the frame's removal drains it" {
    try onFreshThread(struct {
        fn body() !void {
            try frameAtScale();
        }
    }.body);
}
