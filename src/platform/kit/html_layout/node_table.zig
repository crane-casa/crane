//! Which box a node has, and which nodes a pass has seen: tables by a node's number (`platform.LayoutNode`).
//!
//! A layout asks this for each element that it makes a box for, looks at again, moves or frees: with the maps of the standard library it was as much work as breaking a long text into lines
//! (GitHub #2309). Those keep more than is asked for here: the order in which the entries came in, or a mark where one was removed.
//!
//! Here the numbers stand in one row, a number at the first free place from where its hash says, and what belongs to each in another. 0 is no node's number (`LayoutNode.none`) and says that a place
//! is free. One that is removed leaves nothing behind: those after it that would stand further to the front move up (Knuth, The Art of Computer Programming 3, 6.4, Algorithm R). So a miss is
//! as short after many changes as before them.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const Allocator = std.mem.Allocator;

/// One of a pass: it grows to twice its size.
pub fn NodeTable(comptime Value: type) type {
    return NodeTableWith(Value, .{});
}

/// `is_kept`: it stays with the page, and grows by a third, so that it takes no more memory than a map of the standard library but for 154 of the sizes up to 40,000 nodes.
pub fn NodeTableWith(comptime Value: type, comptime how: struct { is_kept: bool = false }) type {
    return struct {
        const Self = @This();
        /// The fewest places that a table with anything in it has.
        const least = 16;

        /// The numbers, and behind them the values: as many as `places`.
        numbers: [*]u64 = undefined,
        values: [*]Value = undefined,
        places: u32 = 0,
        used: u32 = 0,

        pub const empty: Self = .{};

        pub fn deinit(self: *Self, allocator: Allocator) void {
            if (self.places != 0) allocator.free(self.memory());
            self.* = .{};
        }

        pub fn count(self: *const Self) u32 {
            return self.used;
        }

        pub fn capacity(self: *const Self) u32 {
            return self.places;
        }

        /// Whose number is `id`: what it has.
        pub fn get(self: *const Self, id: u64) ?Value {
            return if (self.find(id)) |at| self.values[at] else null;
        }

        pub fn contains(self: *const Self, id: u64) bool {
            return self.find(id) != null;
        }

        pub fn put(self: *Self, allocator: Allocator, id: u64, value: Value) Allocator.Error!void {
            _ = try self.add(allocator, id, value);
        }

        /// `id` has `value` from now on; whether it had none before.
        pub fn add(self: *Self, allocator: Allocator, id: u64, value: Value) Allocator.Error!bool {
            invariant.assert(id != 0, @src());
            // (No more than three quarters full: one that is there is found in two or three steps, and one that is not is known to be none in nine at the most, on the average.)
            if (self.used >= self.places - self.places / 4) try self.grow(allocator, @max(least, self.places + if (how.is_kept) self.places / 3 else self.places));
            var at = self.home(id);
            while (self.numbers[at] != 0) : (at = self.behind(at)) if (self.numbers[at] == id) {
                self.values[at] = value;
                return false;
            };
            self.numbers[at] = id;
            self.values[at] = value;
            self.used += 1;
            return true;
        }

        /// There is room for `size` of them.
        pub fn ensureTotalCapacity(self: *Self, allocator: Allocator, size: u32) Allocator.Error!void {
            const wanted = @max(least, size + size / 3 + 2);
            if (wanted > self.places) try self.grow(allocator, wanted);
        }

        /// Whether `id` was there. It is not any more.
        pub fn remove(self: *Self, id: u64) bool {
            var free = self.find(id) orelse return false;
            var at = free;
            while (true) {
                at = self.behind(at);
                const next = self.numbers[at];
                if (next == 0) break;
                // One whose place would be behind the free one, up to where it stands, stays.
                if (self.distance(self.home(next), at) < self.distance(free, at)) continue;
                self.numbers[free] = next;
                self.values[free] = self.values[at];
                free = at;
            }
            self.numbers[free] = 0;
            self.used -= 1;
            return true;
        }

        pub fn clearRetainingCapacity(self: *Self) void {
            if (self.used == 0) return;
            @memset(self.numbers[0..self.places], 0);
            self.used = 0;
        }

        pub const Entry = struct { id: u64, value: Value };

        /// All of them, in no order that means anything. Nothing is put in or removed meanwhile.
        pub const Iterator = struct {
            table: *const Self,
            at: u32 = 0,

            pub fn next(self: *Iterator) ?Entry {
                while (self.at < self.table.places) {
                    const at = self.at;
                    self.at += 1;
                    if (self.table.numbers[at] != 0) return .{ .id = self.table.numbers[at], .value = self.table.values[at] };
                }
                return null;
            }
        };

        pub fn iterator(self: *const Self) Iterator {
            return .{ .table = self };
        }

        fn find(self: *const Self, id: u64) ?u32 {
            if (self.used == 0 or id == 0) return null;
            var at = self.home(id);
            while (true) : (at = self.behind(at)) {
                const here = self.numbers[at];
                if (here == id) return at;
                if (here == 0) return null;
            }
        }

        /// The place where `id` stands if nobody else does: of both halves of the product, for a number is a slot in its upper half and how often that was used in its lower one, and
        /// the slots of nodes that were made one after the other are as far apart as each other.
        fn home(self: *const Self, id: u64) callconv(hot) u32 {
            const product = @as(u128, id ^ 0xe7037ed1a0b428db) * 0xa0761d6478bd642f;
            const mixed = @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
            return @intCast((mixed >> 32) * self.places >> 32);
        }

        fn behind(self: *const Self, at: u32) callconv(hot) u32 {
            return if (at + 1 == self.places) 0 else at + 1;
        }

        /// How many places `to` is behind `from`, around the end.
        fn distance(self: *const Self, from: u32, to: u32) callconv(hot) u32 {
            return if (to >= from) to - from else to + self.places - from;
        }

        /// In how many words `places` numbers and their values are.
        fn wordsFor(places: u32) usize {
            return @as(usize, places) + (@as(usize, places) * @sizeOf(Value) + @sizeOf(u64) - 1) / @sizeOf(u64);
        }

        fn memory(self: *const Self) []u64 {
            return self.numbers[0..wordsFor(self.places)];
        }

        noinline fn grow(self: *Self, allocator: Allocator, places: u32) Allocator.Error!void {
            comptime std.debug.assert(@alignOf(Value) <= @alignOf(u64));
            // (Not written before the numbers are: `scratch_arena.list`.)
            const words = wordsFor(places);
            const own: []u64 = if (builtin.mode == .debug) try allocator.alloc(u64, words) else @as([*]u64, @ptrCast(@alignCast(allocator.rawAlloc(words * @sizeOf(u64), .of(u64), @returnAddress()) orelse return error.OutOfMemory)))[0..words];
            var larger: Self = .{ .numbers = own.ptr, .values = @ptrCast(own.ptr + places), .places = places, .used = self.used };
            @memset(larger.numbers[0..places], 0);
            var it = self.iterator();
            while (it.next()) |entry| {
                var at = larger.home(entry.id);
                while (larger.numbers[at] != 0) at = larger.behind(at);
                larger.numbers[at] = entry.id;
                larger.values[at] = entry.value;
            }
            if (self.places != 0) allocator.free(self.memory());
            self.* = larger;
        }
    };
}

const testing = std.testing;

/// The number of a node as Crane makes it (src/dom/layout_source.zig `idOf`).
fn numberOf(slot: u64, times: u64) u64 {
    return slot << 32 | times;
}

test "a table of nodes has what a map of the standard library has, whatever is put in and removed" {
    inline for (.{ false, true }) |is_kept| for (0..40) |round| {
        var prng: std.Random.DefaultPrng = .init(testing.random_seed ^ round);
        const random = prng.random();
        var table: NodeTableWith(u32, .{ .is_kept = is_kept }) = .empty;
        defer table.deinit(testing.allocator);
        var map: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        defer map.deinit(testing.allocator);
        const slots = ([_]u64{ 8, 60, 2000 })[random.uintLessThan(usize, 3)];
        for (0..4000) |_| {
            const id = numberOf(1 + 3 * random.uintLessThan(u64, slots), random.uintLessThan(u64, 3));
            switch (random.uintLessThan(u8, 8)) {
                0...3 => {
                    const value = random.int(u32);
                    try testing.expectEqual(!map.contains(id), try table.add(testing.allocator, id, value));
                    try map.put(testing.allocator, id, value);
                },
                4...6 => try testing.expectEqual(map.remove(id), table.remove(id)),
                else => try testing.expectEqual(map.get(id), table.get(id)),
            }
            try testing.expectEqual(map.count(), table.count());
        }
        var it = map.iterator();
        while (it.next()) |entry| try testing.expectEqual(entry.value_ptr.*, table.get(entry.key_ptr.*).?);
        var seen: usize = 0;
        var own = table.iterator();
        while (own.next()) |entry| : (seen += 1) try testing.expectEqual(map.get(entry.id).?, entry.value);
        try testing.expectEqual(map.count(), seen);
        table.clearRetainingCapacity();
        try testing.expectEqual(0, table.count());
        try testing.expectEqual(null, table.get(numberOf(1, 0)));
    };
}

test "nodes that stand one after the other in memory, each so many slots behind the one before, are found in a few steps, and so are the nodes that took their slots" {
    for ([_]u64{ 1, 2, 3, 4, 5, 8, 13, 16, 21, 34, 55, 64, 89, 144, 256, 1597 }) |apart| {
        var table: NodeTableWith(u32, .{ .is_kept = true }) = .empty;
        defer table.deinit(testing.allocator);
        const nodes = 5000;
        for (0..nodes) |n| try table.put(testing.allocator, numberOf(1 + n * apart, 1), @intCast(n));
        for (0..2 * nodes) |n| {
            try testing.expect(table.remove(numberOf(1 + (n % nodes) * apart, 1 + n / nodes)));
            try table.put(testing.allocator, numberOf(1 + (n % nodes) * apart, 2 + n / nodes), 0);
        }
        try testing.expectEqual(nodes, table.count());
        // (At two thirds one that is there is two steps from its place on the average, and the longest run is far under two hundred.)
        try testing.expect(table.capacity() < 2 * nodes);
        var steps: usize = 0;
        var longest: usize = 0;
        for (0..nodes) |n| {
            const id = numberOf(1 + n * apart, 3);
            const own = table.distance(table.home(id), table.find(id).?);
            steps += own;
            longest = @max(longest, own);
        }
        errdefer std.debug.print("{d} slots apart: {d} steps for {d} nodes, {d} at the most\n", .{ apart, steps, nodes, longest });
        try testing.expect(steps < 3 * nodes and longest < 200);
    }
}
