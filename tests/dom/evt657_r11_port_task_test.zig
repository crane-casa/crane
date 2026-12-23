//! The task that tells a message port of its messages is the port's own
//! (GitHub #851).
//!
//! An end of a channel has one "has messages" task in flight at the most, so
//! the end keeps the place for the task's data, and a message allocates none.
//! The place may still be taken by a task posted for an earlier owner - the
//! end was shipped with it in flight - and the new owner is told by a task
//! with memory of its own then. A task that runs, or is dropped by a loop that
//! closed, gives the place back.

const std = @import("std");
const runtime = @import("runtime");
const port_channels = @import("dom").port_channels;
const Channel = port_channels.Channel;
const PortMessage = port_channels.PortMessage;
const TaskSink = runtime.TaskSink;
const testing = std.testing;

/// An owner on this thread, whose loop the test turns.
const Loop = struct {
    sink: *TaskSink,
    got: std.ArrayListUnmanaged(u8) = .empty,

    const hooks: port_channels.ReceiverHooks = .{ .deliver = deliver, .closed = closed };

    fn open() !Loop {
        return .{ .sink = try TaskSink.create(testing.allocator) };
    }

    fn close(self: *Loop) void {
        self.sink.close();
        self.sink.release();
        self.got.deinit(testing.allocator);
    }

    fn owner(self: *Loop) port_channels.Owner {
        return .{ .sink = self.sink, .receiver = self, .generation = 0, .hooks = &hooks };
    }

    fn deliver(receiver: *anyopaque, _: u64, delivery: *port_channels.Delivery) void {
        const self: *Loop = @ptrCast(@alignCast(receiver));
        const message = delivery.next() orelse return;
        defer message.destroy();
        self.got.append(testing.allocator, message.serialized[0]) catch {};
    }

    fn closed(_: *anyopaque, _: u64) void {}

    /// Runs what waits, and what that posts, until nothing does.
    fn turn(self: *Loop) !void {
        var taken: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty;
        defer taken.deinit(testing.allocator);
        while (self.sink.hasPosted()) {
            try self.sink.takeAll(&taken, testing.allocator);
            for (taken.items) |task| task.run(task.data);
            taken.clearRetainingCapacity();
        }
    }
};

/// A message of one byte, in memory that is not the channel's.
fn messageOf(byte: u8) !*PortMessage {
    const bytes = try testing.allocator.alloc(u8, 1);
    bytes[0] = byte;
    var result: runtime.SerializedWithTransfer = .{ .serialized = bytes, .array_buffers = &.{}, .platform_objects = &.{} };
    return PortMessage.create(testing.allocator, &result, &.{});
}

/// A channel whose own allocations are counted.
const Counted = struct {
    memory: std.testing.FailingAllocator,
    channel: *Channel,

    fn open(self: *Counted) !void {
        self.memory = .init(testing.allocator, .{});
        self.channel = try Channel.create(self.memory.allocator());
    }

    fn close(self: *Counted) void {
        self.channel.end(0).discard();
        self.channel.end(1).discard();
    }
};

test "evt657 r11: a message posted to a port that hears its messages allocates nothing for the task that says so" {
    var counted: Counted = undefined;
    try counted.open();
    var loop = try Loop.open();
    defer loop.close();
    defer counted.close();
    const end = counted.channel.end(1);
    end.bind(loop.owner());
    end.enable();
    // The queue's own memory, once.
    counted.channel.end(0).post(try messageOf('a'));
    try loop.turn();
    const before = counted.memory.allocations;
    for ("bcdefgh") |byte| {
        counted.channel.end(0).post(try messageOf(byte));
        try loop.turn();
    }
    // Several at once, told one after another.
    for ("ij") |byte| counted.channel.end(0).post(try messageOf(byte));
    try loop.turn();
    try testing.expectEqualStrings("abcdefghij", loop.got.items);
    try testing.expectEqual(before, counted.memory.allocations);
}

test "evt657 r11: an end shipped with its task in flight tells its new owner with another, and neither is lost" {
    var counted: Counted = undefined;
    try counted.open();
    var first = try Loop.open();
    defer first.close();
    var second = try Loop.open();
    defer second.close();
    defer counted.close();
    const end = counted.channel.end(1);
    end.bind(first.owner());
    end.enable();
    counted.channel.end(0).post(try messageOf('a'));
    // In flight for the first owner, which lets go; the second is told of
    // the message that waits.
    end.unbind();
    end.bind(second.owner());
    end.enable();
    try second.turn();
    try testing.expectEqualStrings("a", second.got.items);
    // The first owner's task finds an end that is not its own.
    try first.turn();
    try testing.expectEqualStrings("", first.got.items);
    // The place is free again.
    const before = counted.memory.allocations;
    counted.channel.end(0).post(try messageOf('b'));
    try second.turn();
    try testing.expectEqualStrings("ab", second.got.items);
    try testing.expectEqual(before, counted.memory.allocations);
}

test "evt657 r11: a task a closed loop drops gives its place back, and the next owner hears the message" {
    var counted: Counted = undefined;
    try counted.open();
    var closing = try Loop.open();
    var next = try Loop.open();
    defer next.close();
    defer counted.close();
    const end = counted.channel.end(1);
    end.bind(closing.owner());
    end.enable();
    counted.channel.end(0).post(try messageOf('a'));
    // The loop closes with the task still in it.
    end.unbind();
    closing.close();
    end.bind(next.owner());
    const before = counted.memory.allocations;
    end.enable();
    try next.turn();
    try testing.expectEqualStrings("a", next.got.items);
    try testing.expectEqual(before, counted.memory.allocations);
}

test "evt657 r11: a primitive's message is the value, and no other value's is made here" {
    const text = "a \xc3\xa9 \xed\xa0\x80";
    const primitives = [_]runtime.JSValue{ .undefined, .null, .{ .boolean = true }, .{ .boolean = false }, .{ .number = -0.0 }, .{ .number = 1.5 }, .{ .string = .{ .data = "", .owned = false } }, .{ .string = .{ .data = text, .owned = false } } };
    for (primitives) |value| {
        const message = (try PortMessage.ofPrimitive(testing.allocator, value)).?;
        defer message.destroy();
        const read = message.primitiveValue().?;
        switch (value) {
            .number => |n| try testing.expectEqual(@as(u64, @bitCast(n)), @as(u64, @bitCast(read.number))),
            // The characters are the message's own.
            .string => |s| {
                try testing.expectEqualStrings(s.data, read.string.data);
                try testing.expect(s.data.len == 0 or s.data.ptr != read.string.data.ptr);
                try testing.expectEqual(@as(u64, s.data.len), message.byteSize());
            },
            else => try testing.expectEqual(value, read),
        }
    }
    try testing.expectEqual(@as(?*PortMessage, null), try PortMessage.ofPrimitive(testing.allocator, .{ .handle = .{ .ptr = @ptrFromInt(8) } }));
    // One the engine wrote is not a primitive's.
    const written = try messageOf('a');
    defer written.destroy();
    try testing.expectEqual(@as(?runtime.JSValue, null), written.primitiveValue());
}
