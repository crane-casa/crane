//! A first-in, first-out list for the Streams queues - a controller's
//! [[queue]], a reader's [[readRequests]] and [[readIntoRequests]], a byte
//! controller's [[pendingPullIntos]], a writable stream's [[writeRequests]]
//! (lane str652, GitHub #652).
//!
//! Each was a std.ArrayList whose head left with `orderedRemove(0)`, which
//! moves every element behind it: reading a stream that holds n chunks
//! cost O(n) a read - 24,000 chunks enqueued, then read, were 167,000
//! instructions a read (two-point, Linux), and 24,000 queued writes 496,000
//! a write. Blink keeps these queues in a HeapDeque (queue_with_sizes.h,
//! readable_stream_generic_reader.h); Gecko in a LinkedList
//! (dom/streams/ReadableStream.h).
//!
//! The list keeps its items contiguous - the queues' steps read them as a
//! slice (`items`) and point into the head (`frontPtr`) - with a head index:
//! `popFront` moves nothing, and the items still queued are moved down to
//! the start only when the space the head left is at least as large as what
//! is still queued, so each item is moved at most once per time the list's
//! length halves: O(1) amortized per item (`moved` counts it, in tests and
//! Debug builds).
//!
//! Every reader holds two of these and every controller one, live or dead,
//! so the head index costs no room: the three counts are 32-bit, and a
//! queue is 24 bytes, where the std.ArrayList it replaced is 24 without
//! its safety lock and 32 with it (every build Crane ships).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");

pub fn Fifo(comptime T: type) type {
    return FifoCounting(T, builtin.is_test or builtin.mode == .debug);
}

/// `Fifo`, saying whether it counts the items it moves (`moved`).
fn FifoCounting(comptime T: type, comptime counts_moves: bool) type {
    return struct {
        const Self = @This();

        /// The storage: `cap` items, of which `buffer[head..end]` are queued
        /// and `buffer[0..head]` already taken. Undefined while `cap` is 0.
        buffer: [*]T = undefined,
        cap: u32 = 0,
        head: u32 = 0,
        end: u32 = 0,
        /// Items moved down by compaction, over the list's life (the tests'
        /// bound on the work `popFront` does).
        moved: if (counts_moves) usize else void = if (counts_moves) 0 else {},

        pub const empty: Self = .{};

        /// The queued items, first first. Valid until the next change.
        pub fn items(self: *const Self) []T {
            if (self.cap == 0) return &.{};
            return self.buffer[self.head..self.end];
        }

        pub fn len(self: *const Self) usize {
            return self.end - self.head;
        }

        /// The first item, in place; null when empty.
        pub fn frontPtr(self: *const Self) ?*T {
            if (self.len() == 0) return null;
            return &self.buffer[self.head];
        }

        /// The last item, in place; null when empty.
        pub fn backPtr(self: *const Self) ?*T {
            if (self.len() == 0) return null;
            return &self.buffer[self.end - 1];
        }

        pub fn append(self: *Self, gpa: std.mem.Allocator, item: T) std.mem.Allocator.Error!void {
            self.compact();
            if (self.end == self.cap) try self.grow(gpa);
            self.buffer[self.end] = item;
            self.end += 1;
        }

        /// Take the first item. The queue must not be empty.
        pub fn popFront(self: *Self) T {
            invariant.assert(self.len() > 0, @src());
            const item = self.buffer[self.head];
            self.head += 1;
            if (self.head == self.end) self.clearRetainingCapacity();
            return item;
        }

        /// Keep the first `n` items queued, drop the rest (the caller has
        /// let go of what they held).
        pub fn shrinkRetainingCapacity(self: *Self, n: usize) void {
            invariant.assert(n <= self.len(), @src());
            self.end = self.head + @as(u32, @intCast(n));
            if (n == 0) self.clearRetainingCapacity();
        }

        pub fn clearRetainingCapacity(self: *Self) void {
            self.head = 0;
            self.end = 0;
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            var storage = self.list();
            storage.deinit(gpa);
            self.* = .{};
        }

        /// The storage as the std.ArrayList that made it.
        fn list(self: *const Self) std.ArrayList(T) {
            if (self.cap == 0) return .empty;
            var storage: std.ArrayList(T) = .fromOwnedSlice(self.buffer[0..self.cap]);
            storage.shrinkRetainingCapacity(self.end);
            return storage;
        }

        /// Room for one more item, by std.ArrayList's own growth (at most
        /// half as much again). A queue of 2^31 items is out of memory.
        fn grow(self: *Self, gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
            if (self.end >= 1 << 31) return error.OutOfMemory;
            var storage = self.list();
            try storage.ensureUnusedCapacity(gpa, 1);
            self.buffer = storage.items.ptr;
            self.cap = @intCast(storage.capacity);
        }

        /// Move what is queued down to the start once the head has left at
        /// least as much space as is still queued.
        fn compact(self: *Self) void {
            if (self.head == 0 or self.head < self.len()) return;
            const live = self.end - self.head;
            std.mem.copyForwards(T, self.buffer[0..live], self.buffer[self.head..self.end]);
            self.head = 0;
            self.end = live;
            if (counts_moves) self.moved += live;
        }
    };
}

const testing = std.testing;

test "first in, first out, interleaved, and the space a head leaves is reused" {
    var q: Fifo(u32) = .empty;
    defer q.deinit(testing.allocator);
    for (0..5) |i| try q.append(testing.allocator, @intCast(i));
    try testing.expectEqual(@as(u32, 0), q.popFront());
    try testing.expectEqual(@as(u32, 1), q.popFront());
    try q.append(testing.allocator, 5);
    try testing.expectEqualSlices(u32, &.{ 2, 3, 4, 5 }, q.items());
    try testing.expectEqual(@as(u32, 2), q.frontPtr().?.*);
    try testing.expectEqual(@as(u32, 5), q.backPtr().?.*);
    var expected: u32 = 2;
    while (q.len() > 0) : (expected += 1) try testing.expectEqual(expected, q.popFront());
    try testing.expect(q.frontPtr() == null);
    try testing.expectEqual(@as(usize, 0), q.head);
}

test "n items queued then taken, or taken as they come, move O(n) items in all" {
    const n = 50_000;
    var q: Fifo(u64) = .empty;
    defer q.deinit(testing.allocator);
    for (0..n) |i| try q.append(testing.allocator, i);
    for (0..n) |i| try testing.expectEqual(@as(u64, i), q.popFront());
    // A burst queued then read moves nothing.
    try testing.expectEqual(@as(usize, 0), q.moved);
    // A producer always ahead of its reader by `lead` items: each item moves
    // at most once per time the list compacts, which is when the head's
    // space reaches what is queued.
    const lead = 1000;
    for (0..lead) |i| try q.append(testing.allocator, i);
    for (0..n) |i| {
        try q.append(testing.allocator, lead + i);
        try testing.expectEqual(@as(u64, i), q.popFront());
    }
    try testing.expect(q.moved <= 2 * n);
    try testing.expectEqual(@as(usize, lead), q.len());
}

test "a release build's queue is no larger than the list it replaced" {
    // Every reader holds two and every controller one, and a page's dead
    // streams wait for the collector with theirs.
    try testing.expect(@sizeOf(FifoCounting(u64, false)) <= @sizeOf(std.ArrayList(u64)));
    try testing.expectEqual(@as(usize, 24), @sizeOf(FifoCounting(u64, false)));
}

test "shrinking keeps the first items, and to none resets the head" {
    var q: Fifo(u8) = .empty;
    defer q.deinit(testing.allocator);
    for (0..6) |i| try q.append(testing.allocator, @intCast(i));
    _ = q.popFront();
    q.shrinkRetainingCapacity(2);
    try testing.expectEqualSlices(u8, &.{ 1, 2 }, q.items());
    q.shrinkRetainingCapacity(0);
    try testing.expectEqual(@as(usize, 0), q.len());
    try testing.expectEqual(@as(usize, 0), q.head);
}
