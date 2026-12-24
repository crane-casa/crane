//! Lane evt657 round 34 (GitHub #947): what AbortSignal.timeout() makes beside its signal is one block, and no table names it.
//!
//! The entry of its window's map of active timers, and the timer of the loop under it, were a block each; the loop had the
//! timer in a table by its number and the window the entry in a list with an index beside it, all of which the end of a signal
//! that nothing waits for undid, step by step: 10,800 instructions from the call to the end of the signal, where Chrome 160
//! takes 5,100. The timer is a part of its entry now, which says where it is among the others, and the signal's end is a plain
//! one (runtime.VTable.ends_plainly).

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = @import("engine");

fn plainEnds() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "plain_object_ends")) return @intCast(counter.value);
    return error.CounterMissing;
}

/// The timers of the page's loop.
fn timersOf(page: h.Page) !*runtime.native_timer.NativeTimerManager {
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    return @ptrCast(@alignCast((realm.timer orelse return error.NoTimer).ctx));
}

fn nothing(_: ?*anyopaque) void {}

fn noTable() !void {
    const page = try h.Page.open();
    defer page.close();
    const timers = try timersOf(page);
    // One that is not the test's, and runs out while the test is at work.
    _ = timers.setTimeout(1, &nothing, null);
    const numbered = timers.timers.count();
    const armed = timers.getActiveTimerCount();
    // Of every length, so that each takes another place among them; a page's own timers beside them.
    try page.run("globalThis.kept = []; globalThis.ids = []; for (let i = 0; i < 300; i++) { kept.push(AbortSignal.timeout(1e8 + (i * 7919) % 1000)); if (i % 10 === 0) ids.push(setTimeout(() => {}, 1e8 + i)); }");
    try testing.expectEqual(armed + 330, timers.getActiveTimerCount());
    try testing.expectEqual(numbered + 30, timers.timers.count());
    try testing.expect(timers.isConsistent());
    // Some go, from anywhere among them.
    try page.run("kept = kept.filter((signal, i) => i % 3 === 0);");
    for (0..3) |_| {
        try page.run("TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try testing.expect(timers.isConsistent());
    // A few may be named by an old word of the stack.
    try testing.expect(timers.getActiveTimerCount() <= armed + 130 + 8);
    try testing.expect(timers.getActiveTimerCount() >= armed + 130);
    try page.run("for (const id of ids) clearTimeout(id);");
    try testing.expectEqual(numbered, timers.timers.count());
    try testing.expect(timers.isConsistent());
}

test "evt657 r34: the timer of a signal is in its entry, and the loop has no number for it" {
    try h.onFreshThread(noTable);
}

const round_size = 2000;

fn endPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    const source = std.fmt.comptimePrint("(function () {{ for (let i = 0; i < {d}; i++) AbortSignal.timeout(1e8); }})(); TestUtils.gc();", .{round_size});
    try page.run(source);
    const timers = try timersOf(page);
    const armed = timers.getActiveTimerCount();
    const before = try plainEnds();
    for (0..3) |_| try page.run(source);
    const ended = try plainEnds() - before;
    errdefer std.debug.print("{d} of {d} ended plainly\n", .{ ended, 3 * round_size });
    try testing.expect(ended >= 3 * round_size * 9 / 10);
    // And the timer of each with it.
    try testing.expect(timers.getActiveTimerCount() <= armed + 8);
    try testing.expect(timers.isConsistent());
}

test "evt657 r34: a signal that nothing waits for ends with no destruction chain, and its timer with it" {
    try h.onFreshThread(endPlainly);
}
