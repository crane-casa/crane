//! A set that has a few members most of the time: what one change of a page asks of a layout is about
//! a handful of boxes, and to make a hash table for each such list is more work than the change
//! itself (GitHub #1834). The first members stand one after the other, and are gone through; one more
//! than there is room for makes the table.

const std = @import("std");
const Allocator = std.mem.Allocator;
const NodeTable = @import("node_table.zig").NodeTable;

pub fn Few(comptime Key: type) type {
    return struct {
        const Self = @This();
        /// So many are found faster than a hash is worked out and looked for.
        const most = 8;

        /// The first `count` of these are the members, as long as `all` has none.
        few: [most]Key = undefined,
        count: u32 = 0,
        /// (The numbers of nodes have a table of their own.)
        all: if (Key == u64) NodeTable(void) else std.AutoHashMapUnmanaged(Key, void) = .empty,

        pub fn contains(self: *const Self, key: Key) bool {
            return if (self.all.count() != 0) self.all.contains(key) else self.isAmongFew(key);
        }

        /// `key` is a member from now on: whether it was none before.
        pub fn add(self: *Self, allocator: Allocator, key: Key) Allocator.Error!bool {
            if (self.all.count() == 0) {
                if (self.isAmongFew(key)) return false;
                if (self.count < most) {
                    self.few[self.count] = key;
                    self.count += 1;
                    return true;
                }
                try self.all.ensureTotalCapacity(allocator, 4 * most);
                for (self.few) |member| if (Key == u64) try self.all.put(allocator, member, {}) else self.all.putAssumeCapacity(member, {});
            }
            return if (Key == u64) self.all.add(allocator, key, {}) else !(try self.all.getOrPut(allocator, key)).found_existing;
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.all.deinit(allocator);
        }

        fn isAmongFew(self: *const Self, key: Key) bool {
            for (self.few[0..self.count]) |member| if (member == key) return true;
            return false;
        }
    };
}

const testing = std.testing;

test "a member is new once, however many there are" {
    var set: Few(u64) = .{};
    defer set.deinit(testing.allocator);
    for (0..40) |n| {
        const key = (n + 1) * 7919;
        try testing.expect(!set.contains(key));
        try testing.expect(try set.add(testing.allocator, key));
        for (0..n + 1) |before| {
            try testing.expect(set.contains((before + 1) * 7919));
            try testing.expect(!try set.add(testing.allocator, (before + 1) * 7919));
        }
        try testing.expect(!set.contains(key + 1));
    }
}

test "a set that has no room for its table is as it was" {
    var set: Few(u32) = .{};
    for (0..8) |key| try testing.expect(try set.add(testing.failing_allocator, @intCast(key)));
    try testing.expectError(error.OutOfMemory, set.add(testing.failing_allocator, 8));
    for (0..8) |key| try testing.expect(set.contains(@intCast(key)) and !try set.add(testing.failing_allocator, @intCast(key)));
    try testing.expect(!set.contains(8));
}
