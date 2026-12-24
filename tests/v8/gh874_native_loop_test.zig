//! Objects that the callbacks of one native loop drop are looked at once or twice each, however many callbacks there are
//! (GitHub #874).
//!
//! A tree walker whose filter makes one object a node cost 8.2 million instructions a node at 40,000 nodes and twice that at
//! 80,000: a collection finds what earlier filters made, that waits until script is back in the callback that called the
//! loop, and every filter's first binding looked at all of it. tests/runtime/gh874_waiting_looks_test.zig has the rule by
//! itself; here are V8's collections and the adapter's list: what a look kept for an outer callback is not looked at again
//! in one that began since, a look that ran out of its time included, and nothing of it is lost. Counted, never timed.
//!
//! And the checkpoint after a callback runs inside that callback: what its host microtasks drop goes between two of them,
//! as at a binding's return into a promise job.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// `scavenge()`: a young collection, with nothing of what it found dead run.
fn scavengeSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    ffi.v8_test_Isolate_MinorGC(@ptrCast(@alignCast(data.?)), 1);
    return .undefined;
}

/// `waiting()`: how many dead objects wait for their finalizers. A builtin, whose return is no binding's.
fn waitingSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    return runtime.JSValue.fromNumber(@floatFromInt(ffi.v8_Debug_QueuedFinalizers(@ptrCast(@alignCast(data.?)))));
}

/// Slices that only their work ends: a look goes over all that waits, however long the host lets this thread wait meanwhile.
const by_work_alone: ffi.FinalizerSlicing = .{ .in_script_ns = std.time.ns_per_hour, .task_ns = std.time.ns_per_hour, .gap_ns = 0, .skip_exits = 0 };

const Test = struct {
    page: fixture.Page,
    scavenge: engine.BuiltinFunction = undefined,
    waiting: engine.BuiltinFunction = undefined,

    fn begin(self: *Test) !void {
        self.* = .{ .page = try fixture.Page.make() };
        errdefer self.page.end();
        self.scavenge = .{ .steps = scavengeSteps, .data = self.page.agent };
        self.waiting = .{ .steps = waitingSteps, .data = self.page.agent };
        try engine.defineBuiltinFunction(self.page.realm, "scavenge", 0, &self.scavenge);
        try engine.defineBuiltinFunction(self.page.realm, "waiting", 0, &self.waiting);
        try fixture.ok(self.page.realm, "globalThis.root = document.createElement('div'); for (let i = 0; i < 600; i++) root.append(document.createElement('p')); globalThis.target = new EventTarget(); globalThis.go = new Event('go');" ++
            // How many wait once script here has made calls enough for a slice after each: a look has half a millisecond.
            "globalThis.rest = () => { for (let k = 0; k < 1000000 && waiting() >= 10; k++) new Event('y'); return waiting(); }; 'ok'");
    }

    fn end(self: *Test) void {
        self.page.end();
    }

    /// `listener`, called by an event that native code fires with no script on the stack: a page's, not the test's own
    /// script, is the outermost callback.
    fn run(self: *Test, comptime listener: []const u8) !void {
        try fixture.ok(self.page.realm, "target.addEventListener('go', () => {" ++ listener ++ "}, { once: true }); 'ok'");
        _ = try fixture.fireFromNative(self.page.realm, "target", "go");
    }

    fn looked(self: *Test) u64 {
        var stats: ffi.FinalizerSliceStats = undefined;
        ffi.v8_Debug_FinalizerSlices(@ptrCast(self.page.agent), &stats);
        return stats.looked_in_callback;
    }
};

/// A walk of 600 nodes whose filter makes an event a node and has the young generation collected at every hundredth: five
/// collections find a hundred each while the loop goes on, and script back in the listener makes calls of its own.
const walk =
    \\let i = 0;
    \\const walker = document.createTreeWalker(root, 1, { acceptNode() { if (++i % 100 === 0) scavenge(); new Event('x'); return 3; } });
    \\walker.nextNode();
    \\globalThis.calls = i;
    \\scavenge();
    \\globalThis.left = rest();
;

test "gh874: what the callbacks of a native loop dropped is looked at twice at most, however many callbacks follow" {
    var one: Test = undefined;
    try one.begin();
    defer one.end();
    const before = one.looked();
    try one.run(walk);
    try fixture.expect(one.page.realm, "calls", "600");
    // Each once by the filter that ran into its collection, and once by the listener the loop returned to.
    const looked = one.looked() - before;
    errdefer std.debug.print("{d} looked at\n", .{looked});
    try testing.expect(looked >= 600);
    try testing.expect(looked <= 2 * 650);
    // And back there every one of them went.
    try fixture.expect(one.page.realm, "left < 10", "true");
}

test "gh874: so it is when every look runs out of its time" {
    var one: Test = undefined;
    try one.begin();
    defer one.end();
    // A look ends at the first question of the clock, and the next return looks on.
    ffi.v8_test_SetFinalizerSlicing(@ptrCast(one.page.agent), &.{ .in_script_ns = 0, .gap_ns = 0, .skip_exits = 0 });
    defer ffi.v8_test_SetFinalizerSlicing(@ptrCast(one.page.agent), &.{});
    const before = one.looked();
    try one.run(walk);
    const looked = one.looked() - before;
    errdefer std.debug.print("{d} looked at\n", .{looked});
    try testing.expect(looked >= 600);
    try testing.expect(looked <= 2 * 650);
    try fixture.expect(one.page.realm, "left < 10", "true");
}

test "gh874: what a listener inside a filter made goes when script is back in the filter, and the filter's own when it is back in the listener around the loop" {
    var one: Test = undefined;
    try one.begin();
    defer one.end();
    const before = one.looked();
    try one.run(
        \\globalThis.kept = [];
        \\let i = 0;
        \\const inner = new EventTarget();
        \\inner.addEventListener('x', () => { for (let k = 0; k < 5; k++) new Event('made'); });
        \\inner.addEventListener('x', () => { if (i % 100 === 0) scavenge(); new Event('made'); });
        \\const walker = document.createTreeWalker(root, 1, { acceptNode() {
        \\  i++;
        \\  const x = new Event('x');
        \\  inner.dispatchEvent(x);
        \\  // The dispatch has returned to the filter, inside which its listeners made theirs. What earlier filters dropped
        \\  // waits on.
        \\  if (i % 100 === 0) kept.push(waiting());
        \\  return 3;
        \\} });
        \\walker.nextNode();
        \\globalThis.left = rest();
    );
    // Each filter's own event, and its seven by a listener: a hundred filters' eight hundred at the first collection, which
    // the filter's return leaves but for the five its own first listener had just made.
    errdefer fixture.expect(one.page.realm, "kept.join(' ')", "") catch {};
    try fixture.expect(one.page.realm, "kept.length === 6 && kept.every((n, at) => n > 0 && n <= 700 * (at + 1))", "true");
    try fixture.expect(one.page.realm, "left < 10", "true");
    const looked = one.looked() - before;
    errdefer std.debug.print("{d} looked at\n", .{looked});
    // Three times at most: by the listener that ran into the collection, by its filter, and by the listener around the loop.
    try testing.expect(looked <= 3 * 600 * 8);
}

/// Eight microtasks, each queueing the next. Each begins with a young collection, which finds what the one before made, says
/// how many wait then, and drops fifty events of its own.
const chain =
    \\globalThis.seen = [];
    \\let left = 8;
    \\const next = () => {
    \\  scavenge();
    \\  seen.push(waiting());
    \\  for (let i = 0; i < 50; i++) new Event('x');
    \\  if (--left > 0) queueMicrotask(next);
    \\};
    \\queueMicrotask(next);
;

test "gh874: in the checkpoint after a callback, what one host microtask dropped goes before the next is over" {
    var one: Test = undefined;
    try one.begin();
    defer one.end();
    ffi.v8_test_SetFinalizerSlicing(@ptrCast(one.page.agent), &by_work_alone);
    try one.run(chain);
    try fixture.expect(one.page.realm, "seen.length", "8");
    // Fifty, and what little else of a microtask is one: no sum of theirs.
    errdefer fixture.expect(one.page.realm, "seen.join(' ')", "") catch {};
    try fixture.expect(one.page.realm, "Math.max(...seen) < 100", "true");
}

test "gh874: in a script's own checkpoint they go between two of them too" {
    var one: Test = undefined;
    try one.begin();
    defer one.end();
    ffi.v8_test_SetFinalizerSlicing(@ptrCast(one.page.agent), &by_work_alone);
    try fixture.ok(one.page.realm, "{" ++ chain ++ "} 'ok'");
    try fixture.expect(one.page.realm, "seen.length", "8");
    errdefer fixture.expect(one.page.realm, "seen.join(' ')", "") catch {};
    try fixture.expect(one.page.realm, "Math.max(...seen) < 100", "true");
}
