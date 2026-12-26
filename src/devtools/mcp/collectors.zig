//! What a page's collectors keep (chrome-devtools-mcp's PageCollector,
//! src/collectors/PageCollector.ts at chrome-devtools-mcp-v1.13.0): items in
//! navigations, the newest first, the current one taking what comes; a new
//! document in the main frame starts a navigation, and only the last
//! `max_navigations` (DEFAULT_MAX_NAVIGATION_SAVED, 3) are kept. Each item
//! has a stable id, from 1, per collector (createIdGenerator).
//!
//! Crane's own (GitHub #1509): what all of them take has an end as well, for a
//! page may log megabytes at a time while nobody asks for them, and how many of
//! a navigation have gone is counted, which the lists say.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// DEFAULT_MAX_NAVIGATION_SAVED.
pub const default_max_navigations: usize = 3;

/// How many bytes a page's collector keeps: ten thousand messages of the size
/// that pages write are half of it.
pub const default_max_bytes: usize = 16 << 20;

/// `T` has `id: u32`, `counted: usize` (0: what the collector has counted for
/// it), `size(*const T) usize` and `deinit(*T, Allocator)`.
pub fn Collector(comptime T: type) type {
    return struct {
        const Self = @This();

        /// Index 0 is the current navigation.
        navigations: std.ArrayList(std.ArrayList(*T)) = .empty,
        /// How many of each of them have gone past a limit.
        gone: std.ArrayList(u32) = .empty,
        /// What the items take, all in all.
        bytes: usize = 0,
        max_bytes: usize = default_max_bytes,
        next_id: u32 = 1,
        /// maxResourcesPerNavigation: the oldest of the current navigation
        /// go first past it.
        max_per_navigation: usize,
        max_navigations: usize = default_max_navigations,

        pub fn deinit(self: *Self, allocator: Allocator) void {
            for (self.navigations.items) |*navigation| {
                for (navigation.items) |item| self.destroy(allocator, item);
                navigation.deinit(allocator);
            }
            self.navigations.deinit(allocator);
            self.gone.deinit(allocator);
        }

        fn destroy(self: *Self, allocator: Allocator, item: *T) void {
            self.bytes -= item.counted;
            item.deinit(allocator);
            allocator.destroy(item);
        }

        fn current(self: *Self, allocator: Allocator) !*std.ArrayList(*T) {
            if (self.navigations.items.len == 0) {
                try self.gone.ensureUnusedCapacity(allocator, 1);
                try self.navigations.append(allocator, .empty);
                self.gone.appendAssumeCapacity(0);
            }
            return &self.navigations.items[0];
        }

        /// The oldest `count` of navigation `at` go.
        fn drop(self: *Self, allocator: Allocator, at: usize, count: usize) void {
            const navigation = &self.navigations.items[at];
            for (navigation.items[0..count]) |old| self.destroy(allocator, old);
            navigation.replaceRangeAssumeCapacity(0, count, &.{});
            self.gone.items[at] +|= @intCast(count);
        }

        /// `item`, which the collector has, takes another number of bytes than
        /// it did. The oldest go until all of them have room again, `item`
        /// among them, but never the newest of all.
        pub fn resized(self: *Self, allocator: Allocator, item: *T) void {
            const size = item.size();
            self.bytes = self.bytes - item.counted + size;
            item.counted = size;
            var at = self.navigations.items.len;
            while (self.bytes > self.max_bytes and at > 0) {
                at -= 1;
                const items = self.navigations.items[at].items;
                const most = items.len - @intFromBool(at == 0);
                var left = self.bytes;
                var count: usize = 0;
                while (count < most and left > self.max_bytes) : (count += 1) left -= items[count].counted;
                self.drop(allocator, at, count);
            }
        }

        /// How many are no longer there of what `data` gives.
        pub fn goneOf(self: *const Self, include_preserved: bool) u32 {
            if (self.gone.items.len == 0) return 0;
            if (!include_preserved) return self.gone.items[0];
            var all: u32 = 0;
            for (self.gone.items) |count| all +|= count;
            return all;
        }

        /// Take `item` (OWNED, allocated with `allocator`) into the current
        /// navigation with the next id.
        pub fn add(self: *Self, allocator: Allocator, item: *T) !void {
            {
                errdefer self.destroy(allocator, item);
                const navigation = try self.current(allocator);
                try navigation.append(allocator, item);
            }
            item.id = self.next_id;
            self.next_id = if (self.next_id == std.math.maxInt(u32)) 0 else self.next_id + 1;
            const count = self.navigations.items[0].items.len;
            if (count > self.max_per_navigation) self.drop(allocator, 0, count - self.max_per_navigation);
            self.resized(allocator, item);
        }

        /// splitAfterNavigation: a new current navigation; with `keep_from`,
        /// the current one's items from that index on move into it (the
        /// network collector's navigation request and what followed it).
        pub fn split(self: *Self, allocator: Allocator, keep_from: ?usize) !void {
            // Room first (for `current`'s one too), so that nothing is lost halfway.
            try self.navigations.ensureUnusedCapacity(allocator, 2);
            try self.gone.ensureUnusedCapacity(allocator, 2);
            var fresh: std.ArrayList(*T) = .empty;
            if (keep_from) |from| {
                const old = try self.current(allocator);
                try fresh.appendSlice(allocator, old.items[from..]);
                old.shrinkRetainingCapacity(from);
            }
            self.navigations.insertAssumeCapacity(0, fresh);
            self.gone.insertAssumeCapacity(0, 0);
            while (self.navigations.items.len > self.max_navigations) {
                var dropped = self.navigations.pop().?;
                _ = self.gone.pop();
                for (dropped.items) |item| self.destroy(allocator, item);
                dropped.deinit(allocator);
            }
        }

        /// getData: the current navigation's items, or with
        /// `include_preserved` every kept navigation's, oldest first.
        pub fn data(self: *Self, arena: Allocator, include_preserved: bool) ![]*T {
            if (self.navigations.items.len == 0) return &.{};
            if (!include_preserved) return arena.dupe(*T, self.navigations.items[0].items);
            var out: std.ArrayList(*T) = .empty;
            var index = self.navigations.items.len;
            while (index > 0) {
                index -= 1;
                try out.appendSlice(arena, self.navigations.items[index].items);
            }
            return out.items;
        }

        /// The current navigation's items (borrowed).
        pub fn currentItems(self: *Self) []*T {
            if (self.navigations.items.len == 0) return &.{};
            return self.navigations.items[0].items;
        }

        /// Where the items that came since id `id` was the next one begin in
        /// the current navigation.
        pub fn indexFrom(self: *Self, id: u32) usize {
            const items = self.currentItems();
            for (items, 0..) |item, i| if (item.id >= id) return i;
            return items.len;
        }

        /// getById: null when no kept navigation has it.
        pub fn byId(self: *Self, id: u32) ?*T {
            for (self.navigations.items) |navigation| {
                for (navigation.items) |item| if (item.id == id) return item;
            }
            return null;
        }
    };
}

/// An item that takes `value` bytes.
const TestItem = struct {
    id: u32 = 0,
    counted: usize = 0,
    value: u32,

    fn size(self: *const TestItem) usize {
        return self.value;
    }

    fn deinit(self: *TestItem, allocator: Allocator) void {
        _ = .{ self, allocator };
    }
};

test "a collector's items have an end in bytes: the oldest go, of the oldest navigation first, never the newest, and are counted" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Collector(TestItem) = .{ .max_per_navigation = 4, .max_bytes = 100 };
    defer c.deinit(allocator);
    const add = struct {
        fn add(collector: *Collector(TestItem), value: u32) !*TestItem {
            const item = try std.testing.allocator.create(TestItem);
            item.* = .{ .value = value };
            try collector.add(std.testing.allocator, item);
            return item;
        }
    }.add;
    try std.testing.expectEqual(@as(u32, 0), c.goneOf(true));
    for (0..3) |_| _ = try add(&c, 20);
    try c.split(allocator, null);
    // 60 bytes of the navigation before, and 60 of this one: the first of all has to go.
    for (0..2) |_| _ = try add(&c, 30);
    try std.testing.expectEqual(@as(usize, 100), c.bytes);
    try std.testing.expectEqual(@as(u32, 0), c.goneOf(false));
    try std.testing.expectEqual(@as(u32, 1), c.goneOf(true));
    try std.testing.expectEqual(@as(u32, 2), (try c.data(arena, true))[0].id);
    // One grows. What is left of the navigation before goes, and then of this one.
    const item = c.byId(5).?;
    item.value = 80;
    c.resized(allocator, item);
    try std.testing.expectEqual(@as(usize, 80), c.bytes);
    try std.testing.expectEqual(@as(u32, 1), c.goneOf(false));
    try std.testing.expectEqual(@as(u32, 4), c.goneOf(true));
    // The newest stays, whatever it takes.
    _ = try add(&c, 300);
    try std.testing.expectEqual(@as(usize, 300), c.bytes);
    try std.testing.expectEqual(@as(usize, 1), (try c.data(arena, true)).len);
    // Past the entries as well.
    c.max_bytes = 1000;
    for (0..5) |_| _ = try add(&c, 1);
    try std.testing.expectEqual(@as(u32, 4), c.goneOf(false));
    // What a navigation takes over is not gone from it.
    try c.split(allocator, 2);
    try std.testing.expectEqual(@as(u32, 0), c.goneOf(false));
    try std.testing.expectEqual(@as(usize, 2), (try c.data(arena, false)).len);
    // Those of a navigation that is not kept any more are not counted either.
    for (0..3) |_| try c.split(allocator, null);
    try std.testing.expectEqual(@as(u32, 0), c.goneOf(true));
    try std.testing.expectEqual(@as(usize, 0), c.bytes);
}

test "a collector keeps three navigations, ids from 1, and the newest navigation is the current one" {
    const Item = TestItem;
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var c: Collector(Item) = .{ .max_per_navigation = 2 };
    defer c.deinit(allocator);
    for (0..3) |v| {
        const item = try allocator.create(Item);
        item.* = .{ .value = @intCast(v) };
        try c.add(allocator, item);
    }
    // Past two per navigation, the oldest went.
    const first = try c.data(arena, false);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqual(@as(u32, 2), first[0].id);
    for (0..3) |_| try c.split(allocator, null);
    const item = try allocator.create(Item);
    item.* = .{ .value = 9 };
    try c.add(allocator, item);
    try std.testing.expectEqual(@as(usize, 1), (try c.data(arena, false)).len);
    // The first navigation is no longer kept.
    try std.testing.expectEqual(@as(usize, 1), (try c.data(arena, true)).len);
    try std.testing.expect(c.byId(2) == null);
    try std.testing.expectEqual(@as(u32, 4), c.byId(4).?.id);
}
