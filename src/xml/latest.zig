//! Names that come and go in order, as what an element declares does with it: whether a name is there already, and where it came last. A tag may have any number of them, and a stranger writes it, so none is held against all the others.
//! Most tags have a few. The first `few` are looked through one after the other, which costs less than to make a number of each name; only those behind them are in a table.
const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const dropping = @import("dropping");
const hot = @import("invariant").hot;

const few = 16;

/// Each key has a value beside it. `Context` has the functions `hash(Key) u32` and `eql(Key, Key) bool`. The keys are BORROWED while they are there.
pub fn Latest(comptime Key: type, comptime Value: type, comptime Context: type) type {
    return struct {
        const Self = @This();

        entries: std.ArrayList(Entry) = .empty,
        /// Where each key of those from `few` on is last. (A map that has no tombstones: a name may come and go for each element.)
        table: std.ArrayHashMapUnmanaged(Key, usize, struct {
            pub fn hash(_: @This(), key: Key) u32 {
                return Context.hash(key);
            }

            pub fn eql(_: @This(), a: Key, b: Key, _: usize) bool {
                return Context.eql(a, b);
            }
        }, true) = .empty,

        pub const Entry = struct {
            key: Key,
            value: Value,
            /// Where the same key was last before it.
            before: ?usize,
        };

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.entries.deinit(allocator);
            self.table.deinit(allocator);
        }

        pub fn len(self: *const Self) usize {
            return self.entries.items.len;
        }

        /// Where `key` is last; null for nowhere.
        pub fn find(self: *const Self, key: Key) callconv(hot) ?usize {
            if (self.entries.items.len > few) if (self.table.get(key)) |at| return at;
            var at = @min(self.entries.items.len, few);
            while (at > 0) {
                at -= 1;
                if (Context.eql(self.entries.items[at].key, key)) return at;
            }
            return null;
        }

        /// `key` is behind all others from here on. Where it was last before; null where it was not there.
        pub fn push(self: *Self, allocator: Allocator, key: Key, value: Value) callconv(hot) Allocator.Error!?usize {
            const before = self.find(key);
            const at = self.entries.items.len;
            const entry = try self.entries.addOne(allocator);
            entry.* = .{ .key = key, .value = value, .before = before };
            if (at >= few) self.table.put(allocator, key, at) catch |err| {
                _ = self.entries.pop();
                return err;
            };
            return before;
        }

        /// Those from `start` on go.
        pub fn popTo(self: *Self, start: usize) callconv(hot) void {
            if (self.entries.items.len > few) self.dropFromTable(start);
            dropping.from(&self.entries, start);
        }

        noinline fn dropFromTable(self: *Self, start: usize) void {
            var at = self.entries.items.len;
            while (at > @max(start, few)) {
                at -= 1;
                const ended = &self.entries.items[at];
                const before = ended.before orelse 0;
                if (before >= few) self.table.getPtr(ended.key).?.* = before else _ = self.table.swapRemove(ended.key);
            }
        }

        /// All go at once. (To empty a table takes as long as it has room, so a large one goes: each tag behind a long one would pay for it.)
        pub fn clear(self: *Self, allocator: Allocator) callconv(hot) void {
            if (self.entries.items.len > few) {
                if (self.table.capacity() > 256) self.table.clearAndFree(allocator) else dropping.all(&self.table);
            }
            dropping.all(&self.entries);
        }
    };
}

/// A name, by its letters.
pub const Letters = struct {
    pub fn hash(name: []const u8) u32 {
        return std.array_hash_map.hashString(name);
    }

    pub fn eql(a: []const u8, b: []const u8) bool {
        return a.len == b.len and std.mem.eql(u8, a, b);
    }
};

/// A local name in a namespace, null for none: what an element may not have two attributes of.
pub const Expanded = struct {
    namespace: ?[]const u8,
    local: []const u8,

    pub const Context = struct {
        pub fn hash(name: Expanded) u32 {
            return Letters.hash(name.local) ^ std.math.rotl(u32, Letters.hash(name.namespace orelse ""), 1);
        }

        pub fn eql(a: Expanded, b: Expanded) bool {
            if (!Letters.eql(a.local, b.local)) return false;
            const left = a.namespace orelse return b.namespace == null;
            return std.mem.eql(u8, left, b.namespace orelse return false);
        }
    };
};

test "names come and go, a few or many" {
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    const all = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    for ([_]usize{ 3, 15, 17, 60 }) |most| {
        var names: Latest([]const u8, usize, Letters) = .{};
        defer names.deinit(testing.allocator);
        // The same kept as a list, and looked through.
        var plain: std.ArrayList([]const u8) = .empty;
        defer plain.deinit(testing.allocator);
        const last = struct {
            fn last(list: []const []const u8, name: []const u8) ?usize {
                var at = list.len;
                while (at > 0) {
                    at -= 1;
                    if (std.mem.eql(u8, list[at], name)) return at;
                }
                return null;
            }
        }.last;
        for (0..3000) |_| {
            const start = random.uintLessThan(usize, all.len);
            const name = all[start..@min(all.len, start + 2)];
            try testing.expectEqual(last(plain.items, name), names.find(name));
            switch (random.uintLessThan(u8, 20)) {
                0 => {
                    names.clear(testing.allocator);
                    dropping.all(&plain);
                },
                1...8 => {
                    const left = random.uintAtMost(usize, plain.items.len);
                    names.popTo(left);
                    dropping.from(&plain, left);
                },
                else => if (plain.items.len < most) {
                    try testing.expectEqual(last(plain.items, name), try names.push(testing.allocator, name, plain.items.len));
                    try plain.append(testing.allocator, name);
                },
            }
            try testing.expectEqual(plain.items.len, names.len());
            for (names.entries.items, 0..) |entry, at| try testing.expectEqual(at, entry.value);
        }
    }
}
