//! runtime.gc.DeferredTeardown.owesHere (GitHub #650): whether a binding that returned to script now would run something.
//!
//! A binding call that has no bracket of its own - `document.createElement` answered from the call's words (engines/v8
//! direct_members.zig) - must not be taken while the agent's safe point owes a collection's dead wrappers or a report: a
//! script that makes and drops elements in one task reaches no other. The question has to be the exit's own answer
//! (`leaveAlgorithmToScript`), at the depth script is at: a finalizer that waits for depth zero is not owed inside a
//! callback, or every call of a long callback would take the long way for nothing.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;

const Owed = DeferredTeardown.Owed;

/// Every single thing the queue can owe.
const each = [_]Owed{
    .{ .relief = true },
    .{ .drain = true },
    .{ .report = true },
    .{ .finalizers = true },
    .{ .fresh = true },
    .{ .batch = true },
    .{ .whole = true },
};

test "node650: at depth zero anything owed runs at the next return, and nothing owed runs nowhere" {
    var queue: DeferredTeardown = .{ .allocator = testing.allocator };
    try testing.expect(!queue.owesHere());
    for (each) |owed| {
        queue.owed = owed;
        try testing.expect(queue.owesHere());
    }
}

test "node650: in a callback's own script only what may run there is owed, and beneath a binding call nothing is" {
    var queue: DeferredTeardown = .{ .allocator = testing.allocator };
    const outer = queue.enterCallback(.{});
    for (each) |owed| {
        queue.owed = owed;
        try testing.expectEqual(owed.fresh or owed.relief or owed.report, queue.owesHere());
    }
    queue.enterAlgorithm();
    for (each) |owed| {
        queue.owed = owed;
        try testing.expect(!queue.owesHere());
    }
    queue.owed = .{};
    queue.leaveAlgorithmToScript();
    queue.leaveCallback(outer);
}
