//! What an IndexedDB transaction has changed, in the order of its keys (backing_store.zig).
//!
//! In one list all behind a new key move up a place. The entries of an index lie behind the
//! records, so that each put() to a store with an index moved most of what the transaction had
//! (GitHub #2001). Here the list is in parts, and a new key moves what is behind it in its part: a
//! B+ tree of two levels, whose upper one, a part's place in the list of parts, stays small.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Change = @import("backing_store.zig").Change;

pub const Changes = struct {
    /// None of them is empty.
    parts: std.ArrayListUnmanaged(Part) = .empty,

    pub const Part = std.ArrayListUnmanaged(Change);

    /// How many changes a part has when it becomes two.
    const most = 128;

    /// Between two changes: before the one at `at` of part `part`, or behind that part's last.
    pub const Place = struct { part: usize = 0, at: usize = 0 };

    pub const Found = struct {
        /// Before the change of the key, or where one belongs.
        place: Place,
        found: bool,
    };

    /// The changes themselves are the caller's to free first (`free`).
    pub fn deinit(self: *Changes, allocator: Allocator) void {
        for (self.parts.items) |*part| part.deinit(allocator);
        self.parts.deinit(allocator);
        self.* = .{};
    }

    /// Every change goes, with its key and value.
    pub fn free(self: *Changes, allocator: Allocator) void {
        for (self.parts.items) |*part| {
            for (part.items) |change| change.free(allocator);
            part.deinit(allocator);
        }
        self.parts.clearRetainingCapacity();
    }

    pub fn isEmpty(self: *const Changes) bool {
        return self.parts.items.len == 0;
    }

    pub fn find(self: *const Changes, key: []const u8) Found {
        // The last part whose first key is not behind it.
        var low: usize = 0;
        var high = self.parts.items.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            switch (std.mem.order(u8, self.parts.items[middle].items[0].key, key)) {
                .lt => low = middle + 1,
                .gt => high = middle,
                .eq => return .{ .place = .{ .part = middle }, .found = true },
            }
        }
        if (low == 0) return .{ .place = .{}, .found = false };
        const part = low - 1;
        const items = self.parts.items[part].items;
        low = 1;
        high = items.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            switch (std.mem.order(u8, items[middle].key, key)) {
                .lt => low = middle + 1,
                .gt => high = middle,
                .eq => return .{ .place = .{ .part = part, .at = middle }, .found = true },
            }
        }
        return .{ .place = .{ .part = part, .at = low }, .found = false };
    }

    /// `change` at `place`, which `find` gave for its key. OWNED from here on.
    pub fn insert(self: *Changes, allocator: Allocator, place: Place, change: Change) Allocator.Error!void {
        if (self.parts.items.len == 0) {
            var part: Part = .empty;
            errdefer part.deinit(allocator);
            try part.append(allocator, change);
            return self.parts.append(allocator, part);
        }
        const at = if (self.parts.items[place.part].items.len < most) place else try self.split(allocator, place);
        try self.parts.items[at.part].insert(allocator, at.at, change);
    }

    /// The part of `place` becomes two, with room in both; where `place` is then.
    fn split(self: *Changes, allocator: Allocator, place: Place) Allocator.Error!Place {
        try self.parts.ensureUnusedCapacity(allocator, 1);
        const length = self.parts.items[place.part].items.len;
        // Keys that only rise leave full parts behind them. (The new one is empty until the
        // caller's insertion, which has its memory already.)
        const from = if (place.at == length and place.part + 1 == self.parts.items.len) length else length / 2;
        var second: Part = try .initCapacity(allocator, @max(most, length - from + 1));
        const part = &self.parts.items[place.part];
        second.appendSliceAssumeCapacity(part.items[from..]);
        part.shrinkRetainingCapacity(from);
        self.parts.insertAssumeCapacity(place.part + 1, second);
        return if (place.at >= from) .{ .part = place.part + 1, .at = place.at - from } else place;
    }

    /// The change behind `place` goes; `place` is before the next one then.
    pub fn remove(self: *Changes, allocator: Allocator, place: Place) Change {
        const at = self.normal(place);
        const part = &self.parts.items[at.part];
        const change = part.orderedRemove(at.at);
        if (part.items.len == 0) {
            part.deinit(allocator);
            _ = self.parts.orderedRemove(at.part);
        }
        return change;
    }

    /// The change behind `place`.
    pub fn behind(self: *const Changes, place: Place) ?*Change {
        const at = self.normal(place);
        return if (at.part < self.parts.items.len) &self.parts.items[at.part].items[at.at] else null;
    }

    /// The change before `place`.
    pub fn before(self: *const Changes, place: Place) ?*Change {
        if (place.at > 0) return &self.parts.items[place.part].items[place.at - 1];
        if (place.part == 0) return null;
        const items = self.parts.items[place.part - 1].items;
        return &items[items.len - 1];
    }

    /// The place behind the change that is behind `place`.
    pub fn forth(self: *const Changes, place: Place) Place {
        const at = self.normal(place);
        return .{ .part = at.part, .at = at.at + 1 };
    }

    /// The place before the change that is before `place`.
    pub fn back(self: *const Changes, place: Place) Place {
        if (place.at > 0) return .{ .part = place.part, .at = place.at - 1 };
        return .{ .part = place.part - 1, .at = self.parts.items[place.part - 1].items.len - 1 };
    }

    /// Behind the last change.
    pub fn end(self: *const Changes) Place {
        const count = self.parts.items.len;
        return if (count == 0) .{} else .{ .part = count - 1, .at = self.parts.items[count - 1].items.len };
    }

    /// `place`, which may be behind a part's last change, as one before the next part's first.
    fn normal(self: *const Changes, place: Place) Place {
        if (place.part >= self.parts.items.len or place.at < self.parts.items[place.part].items.len) return place;
        return .{ .part = place.part + 1 };
    }

    /// All of them as one part. BORROWED: as long as nothing changes.
    pub fn joined(self: *Changes, allocator: Allocator) Allocator.Error![]const Change {
        if (self.parts.items.len == 0) return &.{};
        if (self.parts.items.len > 1) {
            var count: usize = 0;
            for (self.parts.items) |part| count += part.items.len;
            var all: Part = try .initCapacity(allocator, count);
            for (self.parts.items) |*part| {
                all.appendSliceAssumeCapacity(part.items);
                part.deinit(allocator);
            }
            self.parts.items[0] = all;
            self.parts.shrinkRetainingCapacity(1);
        }
        return self.parts.items[0].items;
    }

    /// All of them, which are the caller's. None is left here.
    pub fn take(self: *Changes, allocator: Allocator) Allocator.Error!Part {
        _ = try self.joined(allocator);
        const all: Part = if (self.parts.items.len == 0) .empty else self.parts.items[0];
        self.parts.deinit(allocator);
        self.parts = .empty;
        return all;
    }
};

const testing = std.testing;

/// The keys that `changes` has, forth and back, are those of `expected`.
fn expectKeys(changes: *const Changes, expected: []const u16) !void {
    var place: Changes.Place = .{};
    for (expected) |key| {
        try testing.expectEqual(key, std.mem.readInt(u16, changes.behind(place).?.key[0..2], .big));
        place = changes.forth(place);
    }
    try testing.expectEqual(null, changes.behind(place));
    place = changes.end();
    try testing.expectEqual(null, changes.behind(place));
    var left = expected.len;
    while (left != 0) {
        left -= 1;
        try testing.expectEqual(expected[left], std.mem.readInt(u16, changes.before(place).?.key[0..2], .big));
        place = changes.back(place);
    }
    try testing.expectEqual(null, changes.before(place));
}

fn insertKey(changes: *Changes, key: u16) !void {
    var bytes: [2]u8 = undefined;
    std.mem.writeInt(u16, &bytes, key, .big);
    const at = changes.find(&bytes);
    try testing.expect(!at.found);
    const owned = try testing.allocator.dupe(u8, &bytes);
    errdefer testing.allocator.free(owned);
    try changes.insert(testing.allocator, at.place, .{ .key = owned, .value = null });
}

test "changes stand in the order of their keys, however they come, and go one by one" {
    const count = 5 * Changes.most + 7;
    for ([_]enum { rising, falling, mixed }{ .rising, .falling, .mixed }) |how| {
        var changes: Changes = .{};
        defer changes.deinit(testing.allocator);
        defer changes.free(testing.allocator);
        try testing.expect(changes.isEmpty());
        try expectKeys(&changes, &.{});
        var keys: [count]u16 = undefined;
        for (&keys, 0..) |*key, i| key.* = @intCast(2 * i + 2);
        for (0..count) |i| try insertKey(&changes, keys[
            switch (how) {
                .rising => i,
                .falling => count - 1 - i,
                // (A prime that is no factor of the count.)
                .mixed => i * 271 % count,
            }
        ]);
        try expectKeys(&changes, &keys);
        // Every key and every gap is where it belongs.
        for (0..2 * count + 4) |key| {
            var bytes: [2]u8 = undefined;
            std.mem.writeInt(u16, &bytes, @intCast(key), .big);
            const at = changes.find(&bytes);
            try testing.expectEqual(key != 0 and key % 2 == 0 and key <= 2 * count, at.found);
            const next = if (key <= 2) 2 else std.mem.alignForward(usize, key, 2);
            if (changes.behind(at.place)) |change| try testing.expectEqual(next, std.mem.readInt(u16, change.key[0..2], .big)) else try testing.expect(next > 2 * count);
        }
        // Those from the 100th to the 499th go, in one sweep.
        var bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &bytes, keys[99], .big);
        const from = changes.find(&bytes).place;
        for (0..400) |_| changes.remove(testing.allocator, from).free(testing.allocator);
        var left: [count - 400]u16 = undefined;
        @memcpy(left[0..99], keys[0..99]);
        @memcpy(left[99..], keys[499..]);
        try expectKeys(&changes, &left);
        // One list for the write.
        try testing.expectEqual(left.len, (try changes.joined(testing.allocator)).len);
        try expectKeys(&changes, &left);
        var all = try changes.take(testing.allocator);
        defer all.deinit(testing.allocator);
        defer for (all.items) |change| change.free(testing.allocator);
        try testing.expect(changes.isEmpty());
        for (all.items, left) |change, key| try testing.expectEqual(key, std.mem.readInt(u16, change.key[0..2], .big));
    }
}

test "a change that has no memory leaves the others as they are" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var changes: Changes = .{};
            defer changes.deinit(allocator);
            defer changes.free(allocator);
            for (0..Changes.most + 2) |i| {
                const key = try allocator.dupe(u8, &.{@intCast(i * 101 % 256)});
                errdefer allocator.free(key);
                errdefer {
                    var place: Changes.Place = .{};
                    var before: ?u8 = null;
                    while (changes.behind(place)) |change| : (place = changes.forth(place)) {
                        std.debug.assert(before == null or before.? < change.key[0]);
                        before = change.key[0];
                    }
                }
                try changes.insert(allocator, changes.find(key).place, .{ .key = key, .value = null });
            }
            _ = try changes.joined(allocator);
        }
    }.run, .{});
}
