//! Waiting for a page's asynchronous work in a native test: until the event
//! loop has nothing left to do, never for a fixed short time.
//!
//! `Browser.runEventLoopUntilIdle(ms)` turns the loop until `ms` of WALL time
//! pass or it has no pending work - a task queued, a fetch in flight, a
//! timer, a worker that may post (event_loop.hasPendingWork). A small `ms`
//! before an assertion about asynchronous work (a script fetch, an
//! import(), a force-async script, the load event its task fires) is a
//! deadline, not a wait: on a quiet host the work beats it, on a loaded or
//! starved one the thread may not be scheduled within it at all, and the
//! assertion reads nothing done (lane mem1, 2026-11-22: edges_svg_script_
//! queue's load test FLAKY in main's gate on a loaded chat2, log empty; red
//! 6 of 10 runs alone on one CPU shared with 8 busy loops. Lessons
//! testing-a-test-that-waits-one-turn-races-a-step-that-went-parallel and
//! testing-starve-a-test-of-cpu-to-reproduce-a-flake-that-needs-a-stalled-
//! host).
//!
//! `settle` waits for the work instead: the bound is only a net for a loop
//! that never goes idle, so a starved host gets the time it needs and a
//! quiet one returns at once - and a loop already idle runs one turn that
//! waits for nothing (`runEventLoopBlocking`, the wait-for-work entry, slept
//! up to the whole bound there: GH #630).
//!
//! A loop that still has work at the bound is an error (GH #782): whatever a
//! test leaves running - a worker, an interval - keeps its loop from ever
//! going idle, and the test waited the whole 120 seconds and passed. A test
//! ends what it started, then settles.
//!
//! A page that keeps its loop at work - an interval, a worker, an animation -
//! never settles. `waitForLoad` and `waitForAnswer` wait for the one thing
//! that the test reads next. A run with the loop held (-Dheld-loop=500;
//! GitHub #1447) finds the tests that read it after a fixed time instead.
const std = @import("std");
const give_up = @import("give_up");
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const browser_mod = @import("browser");

/// The most one run until idle takes, and a settle makes two at most: a net
/// for a loop that never goes idle (`error.LoopNeverIdle`), far past any work
/// a test queues even on a starved host (the launcher's per-test timeout is
/// 300 s).
pub const bound_ms: u64 = 120_000;

/// Turn `browser`'s event loop until it has no pending work: every task
/// queued, and what those tasks queued, has run.
pub fn settle(browser: *browser_mod.Browser) !void {
    return settleWithin(browser, bound_ms);
}

/// `settle` with a limit of its own for a run.
///
/// A run ends with work left at its limit - or when another thread posted
/// after its last look, which the next run takes: so work left after two runs
/// in a row is a loop that never goes idle (no clock is read to tell the two
/// apart). A crashed Browser's loop runs nothing more, whatever waits in it:
/// it is as settled as it will be.
pub fn settleWithin(browser: *browser_mod.Browser, limit_ms: u64) !void {
    // counted wait: two runs, as said above.
    for (0..2) |_| {
        _ = try browser.runEventLoopUntilIdle(limit_ms);
        const loop = browser.event_loop orelse return;
        if (browser.crashed() != null or !loop.hasPendingWork()) return;
    }
    return error.LoopNeverIdle;
}

/// How many turns `browser`'s event loop makes in `span_ms` of the machine's
/// time, or a little more, turned as `runEventLoopBlocking` turns it: what a
/// test counts to see that a loop sleeps while nothing comes. Turns during which the engine's own
/// threads work are not counted: these tell the loop nothing when they are
/// done, so it looks for them once a millisecond, for as long as a loaded
/// machine makes them take.
pub fn turnsWithin(browser: *browser_mod.Browser, span_ms: u64) !u64 {
    const loop = browser.event_loop orelse return error.NoEventLoop;
    const elapsed: give_up.Elapsed = .start();
    var turns: u64 = 0;
    while (!elapsed.atLeast(span_ms)) {
        const engine_works = engine.hasPendingEngineWork(loop.agent);
        _ = loop.runOnceBlocking(span_ms);
        if (!engine_works) turns += 1;
    }
    return turns;
}

/// Turn `browser`'s event loop until its page has completely loaded, and the
/// frames of the page's markup with it: a document's load waits for theirs.
pub fn waitForLoad(browser: *browser_mod.Browser) !void {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page's load")) {
        if (dom.document_lifecycle.isCompletelyLoaded(page.document_instance orelse return error.NoDocument)) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.PageNotLoaded;
}

/// Turn `browser`'s event loop until `script` answers `want` in `realm`, the
/// page's own or another of its realms.
pub fn waitForAnswer(browser: *browser_mod.Browser, realm: runtime.Context, script: []const u8, want: []const u8) !void {
    const Report = struct {
        fn threw(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
            std.debug.print("reported: {s}\n", .{info.message});
        }
    };
    const waiting: give_up.Deadline = .default();
    while (waiting.on(script)) {
        const got = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = script }, "", null, std.testing.allocator, .{ .report = Report.threw, .host = null });
        defer std.testing.allocator.free(got);
        if (std.mem.eql(u8, got, want)) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.NoSuchAnswer;
}
