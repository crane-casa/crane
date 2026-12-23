//! What waits for an outer callback is looked at when script is back there, not in every callback that begins before
//! (GitHub #874).
//!
//! An object made in one callback and found dead during a later one waits until script is back in the callback around both
//! (DeferredTeardown, "THE CALLBACK CLOCK"): some frame between may hold it. `leaveCallback` owes the look, and it was the
//! NEXT callback's first binding that made it: a native loop - a tree walker's filter, the host microtasks of one
//! checkpoint - whose callbacks drop objects looked at everything that waited once a callback, the square of their number.
//! What this file counts is how often an object that waits is asked about, never time.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;
const Fresh = DeferredTeardown.FinalizerSteps.Fresh;
const Ran = DeferredTeardown.FinalizerSteps.Ran;

/// An adapter with the dead objects a collection found: each by the stamp of the callback that made it.
const Dead = struct {
    stamps: std.ArrayListUnmanaged(u32) = .empty,
    looks: usize = 0,
    /// How many were asked for their stamp, over all looks.
    asked: usize = 0,
    ran: usize = 0,

    fn steps(self: *Dead) DeferredTeardown.FinalizerSteps {
        return .{ .run = run, .run_fresh = runFresh, .data = self };
    }

    fn run(data: ?*anyopaque) Ran {
        const self: *Dead = @ptrCast(@alignCast(data.?));
        self.ran += self.stamps.items.len;
        self.stamps.clearRetainingCapacity();
        return .{ .done = true };
    }

    fn runFresh(data: ?*anyopaque, _: *const DeferredTeardown, innermost: u32, outermost: u32) Fresh {
        const self: *Dead = @ptrCast(@alignCast(data.?));
        self.looks += 1;
        var waiting: u32 = 0;
        var kept: usize = 0;
        for (self.stamps.items) |stamp| {
            self.asked += 1;
            if (stamp >= innermost) {
                self.ran += 1;
                continue;
            }
            if (stamp >= outermost) waiting = @max(waiting, stamp);
            self.stamps.items[kept] = stamp;
            kept += 1;
        }
        self.stamps.items.len = kept;
        return .{ .done = true, .waiting = waiting };
    }

    /// A collection finds an object dead that was made at `stamp`, and owes the queue a look, as an engine's callback does.
    fn collected(self: *Dead, queue: *DeferredTeardown, stamp: u32) !void {
        try self.stamps.append(testing.allocator, stamp);
        queue.owed.finalizers = true;
        queue.owed.fresh = true;
        queue.owed.batch = true;
    }
};

/// A binding call of the innermost callback's script: its return is a safe point.
fn binding(queue: *DeferredTeardown) void {
    queue.enterAlgorithm();
    queue.leaveAlgorithmToScript();
}

test "gh874: what waits for an outer callback is asked once, however many callbacks begin before script is back there" {
    var dead: Dead = .{};
    defer dead.stamps.deinit(testing.allocator);
    var queue: DeferredTeardown = .{ .allocator = testing.allocator, .finalizer_steps = dead.steps() };
    const outer = queue.enterCallback(.{});
    // A native loop of the outer callback's: the first callback makes an object, the second runs into the collection that
    // finds it dead, a hundred more follow.
    const first = queue.enterCallback(.{});
    const stamp = queue.freshStamp();
    binding(&queue);
    queue.leaveCallback(first);
    for (0..100) |i| {
        const callback = queue.enterCallback(.{});
        if (i == 0) try dead.collected(&queue, stamp);
        binding(&queue);
        binding(&queue);
        queue.leaveCallback(callback);
    }
    try testing.expectEqual(@as(usize, 1), dead.looks);
    try testing.expectEqual(@as(usize, 0), dead.ran);
    // Script is back in the outer callback, which made what they made: now it goes.
    binding(&queue);
    try testing.expectEqual(@as(usize, 1), dead.ran);
    try testing.expectEqual(@as(usize, 2), dead.asked);
    binding(&queue);
    try testing.expectEqual(@as(usize, 2), dead.looks);
    queue.owed.finalizers = false;
    queue.leaveCallback(outer);
}

test "gh874: what a collection finds between two callbacks is looked at in the next, with all that waits" {
    var dead: Dead = .{};
    defer dead.stamps.deinit(testing.allocator);
    var queue: DeferredTeardown = .{ .allocator = testing.allocator, .finalizer_steps = dead.steps() };
    const outer = queue.enterCallback(.{});
    const first = queue.enterCallback(.{});
    const stamp = queue.freshStamp();
    try dead.collected(&queue, stamp - 1);
    binding(&queue);
    queue.leaveCallback(first);
    // The look is owed for what waits; and a collection in the loop itself owes one of its own.
    try dead.collected(&queue, stamp);
    const second = queue.enterCallback(.{});
    binding(&queue);
    try testing.expectEqual(@as(usize, 2), dead.looks);
    try testing.expectEqual(@as(usize, 0), dead.ran);
    // One made in the callback script is in goes at its next return, though others wait.
    try dead.collected(&queue, queue.freshStamp());
    binding(&queue);
    try testing.expectEqual(@as(usize, 1), dead.ran);
    // A callback in a callback: back in this one, what the inner one made is this one's to end.
    const inner = queue.enterCallback(.{});
    try dead.collected(&queue, queue.freshStamp() - 1);
    binding(&queue);
    try testing.expectEqual(@as(usize, 1), dead.ran);
    queue.leaveCallback(inner);
    binding(&queue);
    try testing.expectEqual(@as(usize, 2), dead.ran);
    queue.leaveCallback(second);
    binding(&queue);
    try testing.expectEqual(@as(usize, 4), dead.ran);
    try testing.expectEqual(@as(usize, 0), dead.stamps.items.len);
    queue.owed.finalizers = false;
    queue.leaveCallback(outer);
}

test "gh874: a look taken back by an inner callback is owed again to every callback around it that needs one" {
    // A filter in a native loop dispatches an event, whose listener makes the objects: three callbacks on the stack.
    var dead: Dead = .{};
    defer dead.stamps.deinit(testing.allocator);
    var queue: DeferredTeardown = .{ .allocator = testing.allocator, .finalizer_steps = dead.steps() };
    const outer = queue.enterCallback(.{});
    const nodes = 100;
    for (0..nodes) |i| {
        const filter = queue.enterCallback(.{});
        // The dispatch is a binding call of the filter's; its listener is called from inside it.
        queue.enterAlgorithm();
        const listener = queue.enterCallback(.{});
        const of_listener = queue.freshStamp();
        binding(&queue);
        queue.leaveCallback(listener);
        // A second listener of the same dispatch, which begins with what the first made still waiting, found by a collection
        // that runs while native code goes from one to the other.
        if (i % 10 == 0) try dead.collected(&queue, of_listener);
        const second = queue.enterCallback(.{});
        binding(&queue);
        queue.leaveCallback(second);
        try testing.expectEqual(@as(usize, if (i % 10 == 0) 1 else 0), dead.stamps.items.len);
        queue.leaveAlgorithmToScript();
        // Script is back in the filter, inside which the first listener made it: it goes here, though a callback that began
        // since had no look for it.
        try testing.expectEqual(@as(usize, 0), dead.stamps.items.len);
        queue.leaveCallback(filter);
    }
    try testing.expectEqual(@as(usize, nodes / 10), dead.ran);
    // Asked by the listener after it, and by the filter.
    try testing.expectEqual(@as(usize, 2 * nodes / 10), dead.asked);

    // What a filter itself made, found dead in the next one: it waits for the callback that called the loop, over a hundred
    // filters with a listener's callback in each.
    dead.asked = 0;
    dead.ran = 0;
    var last: u32 = 0;
    for (0..nodes) |i| {
        const filter = queue.enterCallback(.{});
        if (i == 1) try dead.collected(&queue, last);
        last = queue.freshStamp();
        queue.enterAlgorithm();
        const listener = queue.enterCallback(.{});
        binding(&queue);
        queue.leaveCallback(listener);
        queue.leaveAlgorithmToScript();
        queue.leaveCallback(filter);
    }
    try testing.expectEqual(@as(usize, 0), dead.ran);
    try testing.expectEqual(@as(usize, 1), dead.asked);
    // The loop is over, and script is back in the callback that called it.
    binding(&queue);
    try testing.expectEqual(@as(usize, 1), dead.ran);
    try testing.expectEqual(@as(usize, 0), dead.stamps.items.len);
    queue.owed.finalizers = false;
    queue.leaveCallback(outer);
}
