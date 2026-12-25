//! The held-loop variant (-Dheld-loop=MS; GitHub #1447): each call that turns
//! a Browser's event loop loses its own time before its first turn, MS
//! milliseconds of it at most (tests/test_runner/runner.zig `held_loop_ms`),
//! as on a machine that has none to spare. A test that gives the loop a fixed
//! time and then reads what came of it fails with it every time, and not once
//! in a thousand runs. One that looks until it sees goes on: a Browser's calls
//! are held 50 times, and have their time from then on.
//!
//! The test holds the Browser that it makes (`run_probe`), and no other: one may
//! be at work beside it (-Dmany-browsers), whose calls must keep their time.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runner = @import("root");
const Browser = @import("browser").Browser;

/// Run `body` on a thread of its own: a test that makes a Browser on its own
/// thread, with no BrowserHost, starts it there (tests/AGENTS.md: a test
/// that needs a fresh per-thread state).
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
    if (run.failure) |err| return err;
}

/// Have the page count to `to`, one timer after another: work for as many
/// turns.
fn startToCount(browser: *Browser, comptime to: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript("globalThis.count = 0; (function next() { if (++count < " ++ to ++ ") setTimeout(next, 0); })();");
}

fn expectCount(browser: *Browser, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const count = try page.evaluateScriptToString("String(count)", testing.allocator);
    defer testing.allocator.free(count);
    try testing.expectEqualStrings(want, count);
}

/// A call that is given `ms` milliseconds, with work for more turns than one:
/// all of its time is gone before the first, so it has that one and no other.
fn expectOneTurn(browser: *Browser, ms: u32) !void {
    const loop = browser.event_loop orelse return error.NoEventLoop;
    const turns = loop.turns;
    _ = try browser.runEventLoopBlocking(ms);
    try testing.expectEqual(turns + 1, loop.turns);
}

fn eachCallLosesItsTime() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();

    // The variant itself: a run whose Browsers did not hear of it would find
    // nothing, and pass.
    if (runner.held_loop_ms != 0) {
        try startToCount(browser, "50");
        try expectOneTurn(browser, @min(runner.held_loop_ms, 20));
        _ = try browser.runEventLoopUntilIdle(give_up.default_ms);
    }

    browser.run_probe.held_ms = 10;
    try startToCount(browser, "50");
    try expectOneTurn(browser, 10);

    // A call that was given more has the rest.
    _ = try browser.runEventLoopUntilIdle(give_up.default_ms);
    try expectCount(browser, "50");

    // No machine takes the time of a thread for good: after 50 calls a loop
    // that needs time of its own - for an idle period, for thousands of turns -
    // gets it.
    try startToCount(browser, "100");
    // counted wait: the calls of this Browser that are still to be held.
    for (browser.run_probe.held..50) |_| try expectOneTurn(browser, 1);
    // Held, this call would lose all of its time and have one turn.
    browser.run_probe.held_ms = give_up.default_ms;
    _ = try browser.runEventLoopBlocking(give_up.default_ms);
    try expectCount(browser, "100");

    // A hold that a test makes itself stands in for this one.
    const Own = struct {
        given_ms: u64 = 0,
        fn hold(context: *anyopaque, timeout_ms: u64) void {
            const own: *@This() = @ptrCast(@alignCast(context));
            own.given_ms = timeout_ms;
        }
    };
    var own: Own = .{};
    browser.run_probe.before_first_turn = .{ .context = &own, .call = Own.hold };
    _ = try browser.runEventLoopBlocking(10);
    try testing.expectEqual(@as(u64, 10), own.given_ms);
}

test "with the loop held, a call that turns it loses its own time first, 50 times over (GitHub #1447)" {
    try onFreshThread(eachCallLosesItsTime);
}
