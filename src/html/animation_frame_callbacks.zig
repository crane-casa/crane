//! A target object's map of animation frame callbacks and its identifier (HTML 8.12 "Animation frames"): a Document's
//! (src/browser/rendering.zig) and a dedicated worker's global scope's (worker_host.zig).
//!
//! What a page writes to move its work to the next frame is `cancelAnimationFrame(id); id = requestAnimationFrame(f)`, as often
//! as something changes before that frame. So a cancelled callback leaves at once - nothing of a page waits for the frame with
//! it - and to find it costs the same however many wait.
//!
//! The identifier only grows, so a list in the order the callbacks were set in, which is the order they run in, is in the order
//! of their handles too: a handle is found by halves. Its entry gives the callback up and stays, empty, until nothing waits
//! behind it or half of the list is empty, so that what an entry costs to take out was paid for by its own cancel.
//!
//! The browsers: Gecko finds the handle by halves and moves what is behind it up (RequestCallbackManager::Cancel, "stored sorted
//! by handle", dom/base/RequestCallbackManager.h); Blink (FrameRequestCallbackCollection::CancelFrameCallback, core/dom/
//! frame_request_callback_collection.cc) and WebKit (ScriptedAnimationController::cancelCallback, dom/
//! ScriptedAnimationController.cpp) look through the list from its start and do the same. Crane marked the entry and let the
//! frame take it out, so each cancel of such a page passed every one before it (GitHub #925).
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The callbacks of one target object, each with what its owner needs to run it: `Value`, which the map has until it is given
/// back - by `cancel`, `takeOut`, `removeWhere` or a list `take` answered - and then is the caller's to release.
pub fn Callbacks(comptime Value: type) type {
    return struct {
        const Self = @This();

        pub const Entry = struct {
            handle: u32,
            /// Null once it was cancelled, or began to run.
            value: ?Value,
        };
        pub const List = std.ArrayListUnmanaged(Entry);

        /// "An animation frame callback identifier, which is a number that must initially be zero."
        identifier: u32 = 0,
        /// The map: the last entry has a callback, and more than half of them do.
        list: List = .empty,
        /// How many of `list` have none.
        empty: usize = 0,
        /// The storage of the list the last frame took: a page that asks for a frame in each frame needs two.
        spare: List = .empty,

        /// The most entries whose storage waits for the next frame.
        const most_spare = 64;

        /// "Increment target's animation frame callback identifier by one, and let handle be the result."
        pub fn nextHandle(self: *Self) u32 {
            self.identifier +%= 1;
            return self.identifier;
        }

        /// "Set callbacks[handle] to callback", `handle` the last `nextHandle` gave.
        pub fn set(self: *Self, allocator: Allocator, handle: u32, value: Value) error{OutOfMemory}!void {
            try self.list.append(allocator, .{ .handle = handle, .value = value });
        }

        /// How many callbacks the map has.
        pub fn count(self: *const Self) usize {
            return self.list.items.len - self.empty;
        }

        /// "If callbacks[handle] exists, then remove it": what was set for it, or null for a handle that names none.
        pub fn cancel(self: *Self, handle: u32) ?Value {
            const value = takeOut(self.list.items, handle) orelse return null;
            self.empty += 1;
            self.closeUp();
            return value;
        }

        /// What was set for `handle` of `entries`, a map's or those a frame took and has not run yet: its place is empty then.
        pub fn takeOut(entries: []Entry, handle: u32) ?Value {
            var from: usize = 0;
            var to = entries.len;
            while (from < to) {
                const middle = from + (to - from) / 2;
                if (entries[middle].handle < handle) from = middle + 1 else to = middle;
            }
            if (from == entries.len or entries[from].handle != handle) return null;
            defer entries[from].value = null;
            return entries[from].value;
        }

        /// Give each callback that `goes` says no longer belongs in the map to `release`.
        pub fn removeWhere(self: *Self, context: anytype, comptime goes: fn (@TypeOf(context), *const Value) bool, comptime release: fn (Value) void) void {
            for (self.list.items) |*entry| {
                const value = &(entry.value orelse continue);
                if (!goes(context, value)) continue;
                const gone = value.*;
                entry.value = null;
                self.empty += 1;
                release(gone);
            }
            self.closeUp();
        }

        /// Take the empty entries out where nothing waits behind them, and all of them once they are half of the list.
        fn closeUp(self: *Self) void {
            const items = self.list.items;
            var end = items.len;
            while (end != 0 and items[end - 1].value == null) end -= 1;
            self.empty -= items.len - end;
            self.list.items.len = end;
            if (self.empty * 2 < end or self.empty == 0) return;
            var kept: usize = 0;
            for (items[0..end]) |entry| {
                if (entry.value == null) continue;
                items[kept] = entry;
                kept += 1;
            }
            self.list.items.len = kept;
            self.empty = 0;
        }

        /// "Run the animation frame callbacks" steps 1 and 2: every callback the map has now, in order. The map has none then, and
        /// one set from here on is the next frame's. The list goes back with `giveBack`.
        pub fn take(self: *Self) List {
            const taken = self.list;
            self.list = self.spare;
            self.spare = .empty;
            self.empty = 0;
            return taken;
        }

        /// The frame is done with `taken`, whose callbacks have all gone.
        pub fn giveBack(self: *Self, allocator: Allocator, taken: List) void {
            var done = taken;
            done.clearRetainingCapacity();
            if (self.spare.capacity == 0 and done.capacity <= most_spare) self.spare = done else done.deinit(allocator);
        }

        /// The target object goes, and each callback its map has to `release`.
        pub fn deinit(self: *Self, allocator: Allocator, comptime release: fn (Value) void) void {
            for (self.list.items) |entry| if (entry.value) |value| release(value);
            self.list.deinit(allocator);
            self.spare.deinit(allocator);
            self.* = .{ .identifier = self.identifier };
        }
    };
}

// ============================================================================
// Tests (in a page: tests/html/bind621_animation_frames_test.zig)
// ============================================================================

const testing = std.testing;

/// A callback that is a number, which its release adds up.
const Number = struct {
    number: u64,
    released: *u64,

    const Map = Callbacks(Number);

    fn release(self: Number) void {
        self.released.* += self.number;
    }

    /// What it is of `found`, or null.
    fn of(found: ?Number) ?u64 {
        return if (found) |one| one.number else null;
    }
};

test "a cancelled callback is given back at once, and only once" {
    var released: u64 = 0;
    {
        var map: Number.Map = .{};
        defer map.deinit(testing.allocator, Number.release);
        try testing.expectEqual(null, map.cancel(1));
        for (0..3) |i| {
            const handle = map.nextHandle();
            try testing.expectEqual(i + 1, handle);
            try map.set(testing.allocator, handle, .{ .number = 10 * (i + 1), .released = &released });
        }
        try testing.expectEqual(20, Number.of(map.cancel(2)));
        for ([_]u32{ 2, 0, 4 }) |handle| try testing.expectEqual(null, map.cancel(handle));
        try testing.expectEqual(2, map.count());
        // What a frame took is no longer in the map, and is found in the frame's list until it ran.
        const taken = map.take();
        try testing.expectEqual(0, map.count());
        try testing.expectEqual(null, map.cancel(3));
        try testing.expectEqual(30, Number.of(Number.Map.takeOut(taken.items, 3)));
        try testing.expectEqual(null, Number.Map.takeOut(taken.items, 3));
        try testing.expectEqual(10, Number.of(taken.items[0].value));
        taken.items[0].value = null;
        try testing.expectEqual(null, Number.Map.takeOut(taken.items, 1));
        map.giveBack(testing.allocator, taken);
        try map.set(testing.allocator, map.nextHandle(), .{ .number = 40, .released = &released });
        try testing.expectEqual(4, map.identifier);
        try testing.expectEqual(0, released);
    }
    // The target object went with one that waited.
    try testing.expectEqual(40, released);
}

test "a page that cancels its last request and asks again keeps one entry" {
    var released: u64 = 0;
    var map: Number.Map = .{};
    defer map.deinit(testing.allocator, Number.release);
    // Two others wait, one before and one after the first turns.
    try map.set(testing.allocator, map.nextHandle(), .{ .number = 1, .released = &released });
    var last: u32 = 0;
    for (0..10_000) |i| {
        if (i != 0) try testing.expectEqual(i, Number.of(map.cancel(last)));
        last = map.nextHandle();
        try map.set(testing.allocator, last, .{ .number = i + 1, .released = &released });
        if (i == 100) try map.set(testing.allocator, map.nextHandle(), .{ .number = 2, .released = &released });
        try testing.expect(map.list.items.len <= 6);
    }
    try testing.expectEqual(3, map.count());
    try testing.expect(map.list.capacity <= 64);
}

test "the map is what a map of the same steps is" {
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    const random = random_state.random();
    var released: u64 = 0;
    var map: Number.Map = .{};
    defer map.deinit(testing.allocator, Number.release);
    // The same by an ordered map that takes each entry out by itself.
    var model: std.AutoArrayHashMapUnmanaged(u32, u64) = .empty;
    defer model.deinit(testing.allocator);
    for (0..20_000) |step| {
        errdefer std.debug.print("seed {d}, step {d}\n", .{ testing.random_seed, step });
        // It grows and shrinks in turn, up to some hundreds.
        const growing = (step / 2_000) % 2 == 0;
        switch (random.uintLessThan(u32, 1000)) {
            0...989 => |choice| if (choice < @as(u32, if (growing) 600 else 200)) {
                const handle = map.nextHandle();
                try map.set(testing.allocator, handle, .{ .number = step, .released = &released });
                try model.put(testing.allocator, handle, step);
            } else {
                // One that waits, or any number up to the next handle.
                const handle = if (model.count() != 0 and random.boolean()) model.keys()[random.uintLessThan(usize, model.count())] else random.uintAtMost(u32, map.identifier + 1);
                try testing.expectEqual(model.get(handle), Number.of(map.cancel(handle)));
                _ = model.orderedRemove(handle);
            },
            990...994 => {
                const Eighth = struct {
                    fn goes(rest: u64, value: *const Number) bool {
                        return value.number % 8 == rest;
                    }
                };
                const rest = random.uintLessThan(u64, 8);
                var expected: u64 = 0;
                var i: usize = 0;
                while (i < model.count()) if (model.values()[i] % 8 == rest) {
                    expected += model.values()[i];
                    _ = model.orderedRemove(model.keys()[i]);
                } else {
                    i += 1;
                };
                released = 0;
                map.removeWhere(rest, Eighth.goes, Number.release);
                try testing.expectEqual(expected, released);
            },
            else => {
                const taken = map.take();
                var at: usize = 0;
                for (taken.items) |entry| if (entry.value) |value| {
                    try testing.expectEqual(model.keys()[at], entry.handle);
                    try testing.expectEqual(model.values()[at], value.number);
                    at += 1;
                };
                try testing.expectEqual(model.count(), at);
                model.clearRetainingCapacity();
                map.giveBack(testing.allocator, taken);
            },
        }
        try testing.expectEqual(model.count(), map.count());
        const items = map.list.items;
        try testing.expect(items.len == 0 or items[items.len - 1].value != null);
        try testing.expect(map.empty * 2 <= items.len);
    }
}
