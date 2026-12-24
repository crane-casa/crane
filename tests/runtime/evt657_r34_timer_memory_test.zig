//! Lane evt657 round 34 (GitHub #947): a timer in the memory of what it is for (runtime.TimerInterface.setTimeoutIn). It fires, is
//! cleared, is asked how long it still waits and is dropped as one of the manager's own is, among them and in one order with them;
//! the manager makes no block for it and has no number of it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const NativeTimerManager = runtime.native_timer.NativeTimerManager;

/// What a page waits for, with its timer in it.
const Waiting = struct {
    timer: runtime.TimerMemory = undefined,
    id: runtime.TimerId = 0,
    number: usize = 0,
    said: ?*Said = null,

    const Said = struct {
        fired: std.ArrayListUnmanaged(usize) = .empty,
        dropped: usize = 0,
    };

    fn fire(data: ?*anyopaque) void {
        const self: *Waiting = @ptrCast(@alignCast(data.?));
        self.id = 0;
        const said = self.said.?;
        said.fired.append(testing.allocator, self.number) catch {};
        // It may go with its timer at once.
        self.* = undefined;
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Waiting = @ptrCast(@alignCast(data.?));
        const said = self.said.?;
        self.* = undefined;
        said.dropped += 1;
    }

    fn arm(self: *Waiting, timers: runtime.TimerInterface, ms: u64) !void {
        self.id = timers.setTimeoutIn(&self.timer, ms, fire, self, drop);
        try testing.expect(self.id != 0);
    }
};

/// A clock that moves when it is told to.
const Clock = struct {
    now: u64 = 0,

    fn read(context: ?*anyopaque) callconv(.c) u64 {
        const self: *Clock = @ptrCast(@alignCast(context.?));
        return self.now;
    }
};

test "evt657 r34: timers in their callers' memory fire with the manager's own, in the order of their time" {
    var clock: Clock = .{};
    var said: Waiting.Said = .{};
    defer said.fired.deinit(testing.allocator);
    const manager = try NativeTimerManager.initWithClock(testing.allocator, .{ .context = &clock, .monotonic_now = Clock.read });
    defer manager.deinit();
    const timers = manager.timerInterface();
    // The even ones are the manager's: an owned timer's data is not told of its memory.
    var waiting: [60]Waiting = undefined;
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    var order: [waiting.len]usize = undefined;
    for (&order, 0..) |*place, i| place.* = i;
    random_state.random().shuffle(usize, &order);
    for (order) |number| {
        const one = &waiting[number];
        one.* = .{ .number = number, .said = &said };
        if (number % 2 == 0) {
            try testing.expect(timers.setTimeoutOwned(number / 4 * 4, Waiting.fire, one, Waiting.drop) != 0);
        } else try one.arm(timers, number / 4 * 4);
        try testing.expect(manager.isConsistent());
    }
    try testing.expectEqual(waiting.len, manager.getActiveTimerCount());
    try testing.expectEqual(waiting.len / 2, manager.timers.count());
    var at: usize = 0;
    while (manager.getActiveTimerCount() != 0) : (clock.now += std.time.ns_per_ms) {
        _ = manager.poll();
        try testing.expect(manager.isConsistent());
        // Those of one time fire in the order they were armed in.
        for (said.fired.items[at..]) |number| try testing.expectEqual(clock.now / std.time.ns_per_ms, number / 4 * 4);
        at = said.fired.items.len;
    }
    try testing.expectEqual(waiting.len, at);
    var armed_at: [waiting.len]usize = undefined;
    for (order, 0..) |number, i| armed_at[number] = i;
    for (said.fired.items[1..], said.fired.items[0 .. at - 1]) |number, before| {
        if (number / 4 == before / 4) try testing.expect(armed_at[before] < armed_at[number]);
    }
    try testing.expectEqual(0, said.dropped);
}

test "evt657 r34: a timer in its caller's memory says how long it waits, and is cleared from anywhere among the others" {
    var clock: Clock = .{};
    var said: Waiting.Said = .{};
    defer said.fired.deinit(testing.allocator);
    const manager = try NativeTimerManager.initWithClock(testing.allocator, .{ .context = &clock, .monotonic_now = Clock.read });
    const timers = manager.timerInterface();
    var waiting: [40]Waiting = undefined;
    for (&waiting, 0..) |*one, number| {
        one.* = .{ .number = number, .said = &said };
        try one.arm(timers, 10 + (number * 7) % waiting.len);
    }
    clock.now = 4 * std.time.ns_per_ms + 1;
    for (&waiting, 0..) |*one, number| try testing.expectEqual(10 + (number * 7) % waiting.len - 4, timers.remainingMs(one.id).?);
    for (&waiting) |*one| if (one.number % 3 != 0) {
        try testing.expect(timers.clearTimeout(one.id));
        // It is the caller's again.
        one.timer = undefined;
        try testing.expect(manager.isConsistent());
    };
    clock.now = 30 * std.time.ns_per_ms;
    _ = manager.poll();
    for (said.fired.items) |number| try testing.expect(number % 3 == 0 and (number * 7) % waiting.len <= 20);
    const fired = said.fired.items.len;
    const left = manager.getActiveTimerCount();
    try testing.expectEqual(14, fired + left);
    // The manager's end drops what never fired, whose memory goes with it, and clears nothing any more.
    manager.deinit();
    try testing.expectEqual(left, said.dropped);
    try testing.expectEqual(fired, said.fired.items.len);
}

test "evt657 r34: an implementation that keeps its timers itself is given an owned one" {
    const Own = struct {
        armed: ?u64 = null,

        fn set(_: *anyopaque, _: u64, _: runtime.TimerCallback, _: ?*anyopaque) runtime.TimerId {
            return 0;
        }

        fn setOwned(ctx: *anyopaque, ms: u64, _: runtime.TimerCallback, _: ?*anyopaque, _: runtime.TimerDrop) runtime.TimerId {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.armed = ms;
            return 7;
        }

        fn clear(_: *anyopaque, id: runtime.TimerId) bool {
            return id == 7;
        }
    };
    var own: Own = .{};
    const timers: runtime.TimerInterface = .{ .ctx = &own, .vtable = &.{ .setTimeout = Own.set, .setTimeoutOwned = Own.setOwned, .clearTimeout = Own.clear } };
    var one: Waiting = .{};
    try testing.expectEqual(7, timers.setTimeoutIn(&one.timer, 25, Waiting.fire, &one, Waiting.drop));
    try testing.expectEqual(25, own.armed);
    try testing.expect(timers.clearTimeout(7));
}
