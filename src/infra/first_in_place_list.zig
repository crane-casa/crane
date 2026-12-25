//! Not Infra's: a list for the many lists that almost always have one entry,
//! or a few (`InPlaceList`).
//!
//! Its first entry is stored in the list itself; a second one moves them all
//! to a block of their own. So a list of one costs no allocation, and an
//! empty one keeps no storage but the entry's own room.
//!
//! An observer is the case it was made for (node650, GitHub #650): a page
//! makes a ResizeObserver, an IntersectionObserver or a MutationObserver,
//! observes one element with it, disconnects it and drops it. A general list
//! allocates at the first entry (room for several), and either keeps that
//! block until the observer is collected or gives it back at once and pays
//! the allocator twice per observer.
//!
//! A pointer to an entry, and the slice `items` gives, do NOT survive an
//! append or a removal: an append may move every entry from the list to a
//! block or from one block to the next, a removal moves the entries after the
//! one it takes. Nor do they survive the list itself being moved while its
//! entry is in place. Walk by index where the walk removes.
//!
//! The entry and the block's address share their room (a list of 16-byte
//! entries is 24 bytes, as large as std.ArrayListUnmanaged), and the
//! allocator is the caller's to pass, never kept, as std's unmanaged lists
//! take it. A list that had more entries than one keeps its block until
//! `clearAndFree` or `deinit`, whatever its length becomes.
//!
//! The signals that one signal follows, or that follow it, are most often one
//! or two (`AbortSignal.any([a, b])`, GitHub #1179): `InPlaceList(T, 2)`.
//! `ListWithCapacity` (list.zig) is the general one: four entries in place,
//! beside an allocator and a second list, in every list.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn FirstInPlaceList(comptime T: type) type {
    return InPlaceList(T, 1);
}

/// The same list with room for its first `most` entries in itself.
pub fn InPlaceList(comptime T: type, comptime most: u32) type {
    return struct {
        const Self = @This();

        len: u32 = 0,
        /// How many entries `storage.block` has room for; 0 while there is no
        /// block and the entries, if any, are in place.
        block_capacity: u32 = 0,
        storage: Storage = .{ .in_place = undefined },

        const Storage = union {
            in_place: [most]T,
            block: [*]T,
        };

        /// What the first entry with no room in place allocates room for; each
        /// later block has room for twice what the one before had.
        const first_block_capacity = 4;

        /// The entries, in order. Valid until the list is changed; an entry
        /// in place moves with the list itself.
        pub fn items(self: *Self) []T {
            return if (self.block_capacity != 0) self.storage.block[0..self.len] else self.storage.in_place[0..self.len];
        }

        /// `items`, of a list the caller only reads.
        pub fn constItems(self: *const Self) []const T {
            return if (self.block_capacity != 0) self.storage.block[0..self.len] else self.storage.in_place[0..self.len];
        }

        /// How many entries it has room for, where they are now.
        pub inline fn capacity(self: *const Self) u32 {
            return if (self.block_capacity != 0) self.block_capacity else most;
        }

        /// Room for `count` entries more: `appendAssumeCapacity` cannot fail
        /// that many times.
        pub inline fn ensureUnusedCapacity(self: *Self, allocator: Allocator, count: usize) Allocator.Error!void {
            const needed = @as(usize, self.len) + count;
            if (needed > self.capacity()) try self.grow(allocator, needed);
        }

        noinline fn grow(self: *Self, allocator: Allocator, needed: usize) Allocator.Error!void {
            const room: usize = self.capacity();
            const grown = std.math.cast(u32, @max(needed, room * 2, first_block_capacity)) orelse return error.OutOfMemory;
            const block = try allocator.alloc(T, grown);
            @memcpy(block[0..self.len], self.items());
            self.freeBlock(allocator);
            self.block_capacity = grown;
            self.storage = .{ .block = block.ptr };
        }

        pub inline fn appendAssumeCapacity(self: *Self, item: T) void {
            self.len += 1;
            self.items()[self.len - 1] = item;
        }

        pub inline fn append(self: *Self, allocator: Allocator, item: T) Allocator.Error!void {
            try self.ensureUnusedCapacity(allocator, 1);
            self.appendAssumeCapacity(item);
        }

        pub fn appendSlice(self: *Self, allocator: Allocator, more: []const T) Allocator.Error!void {
            try self.ensureUnusedCapacity(allocator, more.len);
            for (more) |item| self.appendAssumeCapacity(item);
        }

        /// Take the entry at `index` out; the ones after it move up.
        pub fn orderedRemove(self: *Self, index: usize) T {
            const all = self.items();
            const removed = all[index];
            std.mem.copyForwards(T, all[index .. all.len - 1], all[index + 1 ..]);
            self.len -= 1;
            return removed;
        }

        /// Take the entry at `index` out; the last one takes its place.
        pub fn swapRemove(self: *Self, index: usize) T {
            const all = self.items();
            const removed = all[index];
            all[index] = all[all.len - 1];
            self.len -= 1;
            return removed;
        }

        /// Empty the list and give its block back, if it has one.
        pub fn clearAndFree(self: *Self, allocator: Allocator) void {
            self.freeBlock(allocator);
            self.* = .{};
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.freeBlock(allocator);
            self.* = undefined;
        }

        fn freeBlock(self: *Self, allocator: Allocator) void {
            if (self.block_capacity != 0) allocator.free(self.storage.block[0..self.block_capacity]);
        }
    };
}

const testing = std.testing;

test "FirstInPlaceList - a list is its entry and one word more" {
    // Checked optimized: in a safe build the union carries the tag that
    // checks which of its two fields is read.
    const word = @sizeOf(usize);
    inline for (.{ u8, f64, [2]u64, [5]u64 }) |T| {
        const bound = @max(@sizeOf(T), word) + word;
        const checked = if (std.debug.runtime_safety) word else 0;
        try comptime testing.expect(@sizeOf(FirstInPlaceList(T)) <= bound + checked);
    }
}

test "InPlaceList - as many as have room in place allocate nothing, and one more moves them all" {
    inline for (.{ 1, 2, 3 }) |most| {
        var list: InPlaceList(u64, most) = .{};
        for (0..most) |i| try list.append(testing.failing_allocator, i);
        try testing.expectEqual(most, list.capacity());
        try testing.expectError(error.OutOfMemory, list.append(testing.failing_allocator, most));
        try testing.expectEqual(most, list.len);
        try list.append(testing.allocator, most);
        try testing.expect(list.capacity() > most);
        for (list.constItems(), 0..) |item, i| try testing.expectEqual(i, item);
        // It keeps its block when most of them go.
        while (list.len > 1) _ = list.orderedRemove(list.len - 1);
        try list.append(testing.failing_allocator, 7);
        try testing.expectEqualSlices(u64, &.{ 0, 7 }, list.items());
        list.deinit(testing.allocator);
    }
    const word = @sizeOf(usize);
    try comptime testing.expect(@sizeOf(InPlaceList([2]u64, 2)) <= 5 * word + (if (std.debug.runtime_safety) word else 0));
}

test "FirstInPlaceList - one entry allocates nothing" {
    var list: FirstInPlaceList(u64) = .{};
    // An allocator that fails every request: the first entry asks for none.
    try list.append(testing.failing_allocator, 7);
    try testing.expectEqualSlices(u64, &.{7}, list.items());
    try testing.expectEqual(7, list.orderedRemove(0));
    try testing.expectEqual(0, list.items().len);
    // Its room is used again.
    try list.append(testing.failing_allocator, 8);
    try testing.expectEqualSlices(u64, &.{8}, list.constItems());
    list.clearAndFree(testing.failing_allocator);
    try testing.expectEqual(0, list.len);
}

test "FirstInPlaceList - grows from one to two to many, in order" {
    var list: FirstInPlaceList(u32) = .{};
    defer list.deinit(testing.allocator);
    try list.append(testing.allocator, 0);
    try testing.expectEqualSlices(u32, &.{0}, list.items());
    // The second entry takes the first to a block with it.
    try list.append(testing.allocator, 1);
    try testing.expectEqualSlices(u32, &.{ 0, 1 }, list.items());
    // Past the first block and the ones after it.
    for (2..100) |i| {
        try list.append(testing.allocator, @intCast(i));
        try testing.expectEqual(i + 1, list.len);
    }
    for (list.constItems(), 0..) |item, i| try testing.expectEqual(@as(u32, @intCast(i)), item);
}

test "FirstInPlaceList - the first entry removed while others exist" {
    var list: FirstInPlaceList(u32) = .{};
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, &.{ 1, 2, 3, 4 });
    try testing.expectEqual(1, list.orderedRemove(0));
    try testing.expectEqualSlices(u32, &.{ 2, 3, 4 }, list.items());
    try testing.expectEqual(2, list.swapRemove(0));
    try testing.expectEqualSlices(u32, &.{ 4, 3 }, list.items());
    try testing.expectEqual(3, list.orderedRemove(1));
    try testing.expectEqualSlices(u32, &.{4}, list.items());
}

test "FirstInPlaceList - shrinks back to one and to none, and grows again" {
    var list: FirstInPlaceList(u32) = .{};
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, &.{ 1, 2, 3 });
    _ = list.orderedRemove(0);
    _ = list.orderedRemove(0);
    try testing.expectEqualSlices(u32, &.{3}, list.items());
    // It still has its block: room for more is there without the allocator.
    try list.append(testing.failing_allocator, 4);
    try testing.expectEqualSlices(u32, &.{ 3, 4 }, list.items());
    _ = list.orderedRemove(1);
    _ = list.orderedRemove(0);
    try testing.expectEqual(0, list.items().len);
    for (0..9) |i| try list.append(testing.allocator, @intCast(i));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 }, list.items());
}

test "FirstInPlaceList - entries removed while the list is walked by index" {
    // As the observers forget the targets that were collected, with one
    // entry in place and with a block.
    inline for (.{ 1, 2, 3, 10 }) |count| {
        var list: FirstInPlaceList(u32) = .{};
        defer list.deinit(testing.allocator);
        for (0..count) |i| try list.append(testing.allocator, @intCast(i));
        var i: usize = 0;
        while (i < list.len) {
            if (list.items()[i] % 2 == 0) _ = list.orderedRemove(i) else i += 1;
        }
        try testing.expectEqual(count / 2, list.len);
        for (list.items(), 0..) |item, at| try testing.expectEqual(2 * at + 1, item);
    }
}

test "FirstInPlaceList - a second entry that finds no memory leaves the first" {
    var list: FirstInPlaceList(u32) = .{};
    try list.append(testing.failing_allocator, 1);
    try testing.expectError(error.OutOfMemory, list.append(testing.failing_allocator, 2));
    try testing.expectEqualSlices(u32, &.{1}, list.items());
}

test "FirstInPlaceList - clearAndFree gives the block back and the list is as new" {
    var list: FirstInPlaceList(u32) = .{};
    try list.appendSlice(testing.allocator, &.{ 1, 2, 3 });
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, list.items());
    // testing.allocator fails the test at its end if the block is still held.
    list.clearAndFree(testing.allocator);
    try testing.expectEqual(0, list.len);
    try list.append(testing.failing_allocator, 4);
    try testing.expectEqualSlices(u32, &.{4}, list.items());
}

test "FirstInPlaceList - room asked for is there for appendAssumeCapacity" {
    var list: FirstInPlaceList(u32) = .{};
    defer list.deinit(testing.allocator);
    try list.ensureUnusedCapacity(testing.allocator, 9);
    for (0..9) |i| list.appendAssumeCapacity(@intCast(i));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 }, list.items());
    try list.appendSlice(testing.allocator, &.{});
    try testing.expectEqual(9, list.len);
}
