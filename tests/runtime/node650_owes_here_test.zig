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

test "node650: at depth zero what is owed runs at the next return, but for what only a callback's return looks at" {
    var queue: DeferredTeardown = .{ .allocator = testing.allocator };
    try testing.expect(!queue.owesHere());
    for (each) |owed| {
        queue.owed = owed;
        // `fresh` and `batch` say something of the finalizers, which `finalizers` owes.
        try testing.expectEqual(!owed.fresh and !owed.batch, queue.owesHere());
    }
    // Beneath a slice of the queue's own, a return runs nothing.
    queue.slicing = true;
    for (each) |owed| {
        queue.owed = owed;
        try testing.expect(!queue.owesHere());
    }
}

test "node650: finalizers that wait for their pacing let a return pass, and it counts as one of those they wait for" {
    var queue: DeferredTeardown = .{ .allocator = testing.allocator };
    // A page that drops ten thousand objects owes finalizers for a hundred slices; between two slices no return runs
    // any, and a call that is no bracket of its own must stay so.
    queue.owed = .{ .finalizers = true };
    queue.finalizer_skip = 3;
    for (0..3) |i| {
        try testing.expect(!queue.owesHere());
        try testing.expectEqual(@as(u32, @intCast(2 - i)), queue.finalizer_skip);
    }
    try testing.expect(queue.owesHere());
    // A collection queued more since: the next return asks, whatever the pacing. So does a requested collection's.
    queue.finalizer_skip = 3;
    queue.owed = .{ .finalizers = true, .batch = true };
    try testing.expect(queue.owesHere());
    queue.owed = .{ .finalizers = true, .whole = true };
    try testing.expect(queue.owesHere());
    // And what is owed beside them is not theirs to put off.
    queue.owed = .{ .finalizers = true, .report = true };
    try testing.expect(queue.owesHere());
    try testing.expectEqual(@as(u32, 3), queue.finalizer_skip);

    // In a callback's own script, the fresh ones alike.
    const outer = queue.enterCallback(.{});
    queue.owed = .{ .finalizers = true, .fresh = true };
    try testing.expect(!queue.owesHere());
    try testing.expectEqual(@as(u32, 2), queue.finalizer_skip);
    queue.finalizer_skip = 0;
    try testing.expect(queue.owesHere());
    queue.owed = .{};
    queue.leaveCallback(outer);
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
