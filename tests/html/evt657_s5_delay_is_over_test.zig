//! Lane evt657 (GitHub #1190): `scheduler.postTask(callback, { delay })`, when its delay is over.
//!
//! Prioritized Task Scheduling, 2.4.2 "schedule a postTask task", step 13: "run steps after a timeout given scheduler's relevant global
//! object, "scheduler-postTask", delay, and the following steps: if signal is null or signal is not aborted, then run enqueueSteps". HTML
//! runs those steps in parallel, as soon as the wait is over: it is they that queue a task, and the task is the scheduler's own. So the
//! task has its place from that moment, before the task of a timer that is due after it, and where its priority puts it. Nothing is
//! queued on the timer task source for it first.
//!
//! Asked on 2026-12-24, with a page that is busy until all of its waits are over: Chrome 160 gives all of these answers, but for waits
//! less than 8 ms apart, which it rounds; Firefox 162 gives those of the timers and the default priority to the millisecond, and has a
//! user-blocking task in front of the timers that are due after it and behind those before. (Where a raised task goes among tasks that
//! wait already is each browser's to say: 4.1.3.)
//!
//! On a clock that only the page's script moves (platform `virtual_clock`): each case has all of its waits over at one look of the loop.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

/// `advanceClock(ms)`: the page's clock moves, and nothing runs meanwhile.
fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const of: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    platform.adapter.advanceClock(of, @intFromFloat(args[0].number * std.time.ns_per_ms));
    return .undefined;
}

const helpers =
    \\const order = [], note = (name) => () => { order.push(name); };
    \\const timer = (name, ms) => new Promise((done) => setTimeout(() => { order.push(name); done(); }, ms));
    \\const task = (name, delay, options) => scheduler.postTask(note(name), { delay, ...options });
;

const Case = struct {
    what: []const u8,
    /// It answers with what is awaited before the order is read.
    script: []const u8,
    answer: []const u8,
};

const cases = [_]Case{
    .{
        .what = "one between two timers that are as long as its delay runs between them",
        .script = "const all = [timer('a timer before it', 15), task('late', 15), timer('a timer after it', 15)]; advanceClock(15); return all;",
        .answer = "a timer before it, late, a timer after it",
    },
    .{
        .what = "one whose delay is over before a timer is due runs before the timer, whichever was asked for first",
        .script = "const all = [timer('a timer', 15), task('late', 10), timer('a later timer', 20), task('later', 17)]; advanceClock(30); return all;",
        .answer = "late, a timer, later, a later timer",
    },
    .{
        .what = "the delays count one by one, and each task is queued as its own is over",
        .script = "const all = [task('second', 20), task('first', 10), task('third', 20)]; advanceClock(20); return all;",
        .answer = "first, second, third",
    },
    .{
        .what = "a user-blocking one goes in front of the timers, and one of the background behind them",
        .script =
        \\const all = [timer('a timer before them', 15), task('background', 15, { priority: 'background' }), task('blocking', 15, { priority: 'user-blocking' }), timer('a timer after them', 15)];
        \\advanceClock(15);
        \\return all;
        ,
        .answer = "blocking, a timer before them, a timer after them, background",
    },
    .{
        .what = "one has the priority that its signal has when its delay is over",
        .script =
        \\const up = new TaskController({ priority: 'background' }), down = new TaskController({ priority: 'user-blocking' });
        \\const all = [timer('a timer before them', 15), task('lowered', 15, { signal: down.signal }), task('raised', 15, { signal: up.signal }), timer('a timer after them', 15)];
        \\up.setPriority('user-blocking'); down.setPriority('background');
        \\advanceClock(15);
        \\return all;
        ,
        .answer = "raised, a timer before them, a timer after them, lowered",
    },
    .{
        .what = "one whose signal is aborted once its delay is over, and before the loop has looked, does not run",
        .script =
        \\const c = new AbortController();
        \\const all = [task('aborted', 15, { signal: c.signal }).catch((e) => { order.push('threw ' + e); }), timer('a timer', 15)];
        \\advanceClock(15);
        \\c.abort('stopped');
        \\return all;
        ,
        .answer = "threw stopped, a timer",
    },
};

test "evt657 s5: a task of the page's scheduler has its place from the moment that its delay is over" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
    defer browser.deinit();
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    advance.data = state.browser orelse return error.NoPlatformState;
    try browser.navigateWithOptions("https://evt657-s5.test/page.html", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://evt657-s5.test/page.html" });
    try loop_settle.settle(browser);
    try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &advance);
    var failed = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; {{ {s} const start = () => {{ {s} }}; Promise.all(start()).then(() => {{ answer = order.join(', '); }}, (e) => {{ answer = 'failed: ' + e; }}); }}", .{ helpers, case.script });
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("String(answer)", testing.allocator);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case.answer, found) catch {
            std.debug.print("{s}\n", .{case.what});
            failed = true;
        };
    }
    try testing.expect(!failed);
}
