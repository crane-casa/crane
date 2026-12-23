//! A port that nobody started is not told that the other end of its channel is gone (GitHub #892, lane evt657).
//!
//! What a port does when it is told is end its pending activity, which it has while its queue is enabled: a page that makes a
//! channel and drops it posted a task for the port that went with it, with memory of its own, to a loop that found nobody. No
//! event is fired of it (whatwg/html#13016). A port that was started is told as before.

const std = @import("std");
const runtime = @import("runtime");
const port_channels = @import("dom").port_channels;
const Channel = port_channels.Channel;
const TaskSink = runtime.TaskSink;
const testing = std.testing;

const Receiver = struct {
    told: usize = 0,

    const hooks: port_channels.ReceiverHooks = .{ .deliver = deliver, .closed = closed };

    fn owner(self: *Receiver, sink: *TaskSink) port_channels.Owner {
        return .{ .sink = sink, .receiver = self, .generation = 0, .hooks = &hooks };
    }

    fn deliver(_: *anyopaque, _: u64, _: *port_channels.Delivery) void {}

    fn closed(receiver: *anyopaque, _: u64) void {
        const self: *Receiver = @ptrCast(@alignCast(receiver));
        self.told += 1;
    }
};

test "evt657 r14: the end of a port's peer is told to a port that was started, and to no other" {
    const sink = try TaskSink.create(testing.allocator);
    defer sink.release();
    defer sink.close();
    for ([_]bool{ false, true }) |started| {
        const channel = try Channel.create(testing.allocator);
        var receivers: [2]Receiver = .{ .{}, .{} };
        for (&receivers, 0..) |*receiver, side| channel.end(@intCast(side)).bind(receiver.owner(sink));
        if (started) channel.end(1).enable();
        channel.end(0).discard();
        try testing.expectEqual(started, sink.hasPosted());
        var taken: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer taken.deinit(testing.allocator);
        try sink.takeAll(&taken, testing.allocator);
        for (taken.items) |task| task.run(task.data);
        try testing.expectEqual(@intFromBool(started), receivers[1].told);
        // It is not entangled either way, so one started from here on has nobody to hear.
        channel.end(1).enable();
        try testing.expect(!channel.end(1).state().entangled);
        try testing.expect(!sink.hasPosted());
        channel.end(1).discard();
    }
}
