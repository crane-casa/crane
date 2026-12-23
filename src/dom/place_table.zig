//! A hash table whose places hold what a look-up needs beside the key, so that it reads one line of memory for them (lane
//! sel667, GitHub #551).
//!
//! `document.getElementById(id)` is two look-ups, the number of the text and the element with that number, and each asked
//! std's map three lines: a byte that says whether a place is used, the key, and the value, which lie in three arrays. A
//! page with some thousand IDs finds none of them in the first cache. The three browsers' tables hold key and value
//! together as well and are probed at each use (Blink's WTF HashTable, WebKit's HashTable, Gecko's PLDHashTable).
//!
//! `Place` is the caller's: eight or sixteen bytes that say whether they are free, and which place is their first choice
//! (`home`, thirty-two bits of a hash; the low ones count). A key that finds its choice taken goes into the next free place
//! after it. One that is taken out leaves no mark: the keys behind it that would have liked its place move up, so a table
//! that keys come to and go from for ever stays as quick as a new one, and there is nothing to sweep.
const std = @import("std");
const invariant = @import("invariant");

pub fn PlaceTable(comptime Place: type) type {
    if (@sizeOf(Place) != 8 and @sizeOf(Place) != 16) @compileError("a place shares its line of memory evenly");
    return struct {
        const Self = @This();

        places: [*]Place = undefined,
        /// How many places there are: a power of two, or none before the first key. A quarter of them is free, or more.
        len: u32 = 0,
        /// How many of them are used.
        count: u32 = 0,

        /// The fewest places a table with a key has.
        pub const least = 8;

        comptime {
            // Two words: a document keeps one in its state.
            std.debug.assert(@sizeOf(Self) == 16);
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            if (self.len != 0) allocator.free(self.items());
            self.* = .{};
        }

        /// Every place, the free ones too.
        pub inline fn items(self: *const Self) []Place {
            return if (self.len == 0) &.{} else self.places[0..self.len];
        }

        /// The place whose key `wanted.is(place)` says is the one, `hash` its first choice. Null: the table has none.
        pub inline fn find(self: *const Self, hash: u32, wanted: anytype) ?*Place {
            if (self.len == 0) return null;
            const mask = self.len - 1;
            var at = hash & mask;
            // It ends at a free place, of which there always is one.
            while (true) : (at = (at + 1) & mask) {
                const place = &self.places[at];
                if (place.isFree()) return null;
                if (wanted.is(place)) return place;
            }
        }

        /// The place of a key, or the free one that a new key takes, with room made for it. The caller fills a free one and
        /// says so (`took`), before anything else is asked of the table, or leaves it free.
        pub inline fn findOrFree(self: *Self, allocator: std.mem.Allocator, hash: u32, wanted: anytype) error{OutOfMemory}!*Place {
            if (self.isFull()) {
                // A table does not grow for a key it has.
                if (self.find(hash, wanted)) |place| return place;
                try self.resize(allocator, @max(least, self.len * 2));
            }
            const mask = self.len - 1;
            var at = hash & mask;
            while (true) : (at = (at + 1) & mask) {
                const place = &self.places[at];
                if (place.isFree() or wanted.is(place)) return place;
            }
        }

        /// One key more would leave less than a quarter of the places free.
        inline fn isFull(self: *const Self) bool {
            return @as(u64, self.count + 1) * 4 > @as(u64, self.len) * 3;
        }

        /// The free place `findOrFree` gave has its key now.
        pub inline fn took(self: *Self, place: *const Place) void {
            invariant.assert(!place.isFree(), @src());
            self.count += 1;
        }

        /// Take `place`'s key out. The keys behind it, up to the next free place, move up where that brings them nearer to
        /// their first choice. No other place's address holds after this.
        pub fn remove(self: *Self, place: *Place) void {
            const mask = self.len - 1;
            var hole: u32 = @intCast(place - self.places);
            var at = hole;
            while (true) {
                at = (at + 1) & mask;
                const next = self.places[at];
                if (next.isFree()) break;
                // Its first choice is not between the hole and it: it may stand in the hole.
                if ((at -% next.home()) & mask >= (at -% hole) & mask) {
                    self.places[hole] = next;
                    hole = at;
                }
            }
            self.places[hole] = Place.free;
            self.count -= 1;
        }

        /// Another number of places, for the same keys: at least a quarter of them free.
        pub fn resize(self: *Self, allocator: std.mem.Allocator, len: u32) error{OutOfMemory}!void {
            invariant.assert(std.math.isPowerOfTwo(len) and @as(u64, self.count) * 4 <= @as(u64, len) * 3, @src());
            const places = try allocator.alloc(Place, len);
            @memset(places, Place.free);
            for (self.items()) |place| {
                if (place.isFree()) continue;
                var at = place.home() & (len - 1);
                while (!places[at].isFree()) at = (at + 1) & (len - 1);
                places[at] = place;
            }
            if (self.len != 0) allocator.free(self.items());
            self.places = places.ptr;
            self.len = len;
        }

        /// The table has the keys of `kept` alone, which are not in its own places, where it is.
        pub fn refill(self: *Self, kept: []const Place) void {
            invariant.assert(@as(u64, kept.len) * 4 <= @as(u64, self.len) * 3, @src());
            @memset(self.items(), Place.free);
            const mask = self.len - 1;
            for (kept) |place| {
                var at = place.home() & mask;
                while (!self.places[at].isFree()) at = (at + 1) & mask;
                self.places[at] = place;
            }
            self.count = @intCast(kept.len);
        }

        /// A table with no key keeps its places, but for one that had more than `most`.
        pub fn clear(self: *Self, allocator: std.mem.Allocator, most: u32) void {
            if (self.len > most) return self.deinit(allocator);
            @memset(self.items(), Place.free);
            self.count = 0;
        }

        /// Every key is found from its first choice on, and the count is theirs (tests).
        pub fn isSound(self: *const Self) bool {
            var used: u32 = 0;
            for (self.items(), 0..) |place, at| {
                if (place.isFree()) continue;
                used += 1;
                var from = place.home() & (self.len - 1);
                while (from != at) : (from = (from + 1) & (self.len - 1)) if (self.places[from].isFree()) return false;
            }
            return used == self.count and (self.len == 0 or @as(u64, used) * 4 <= @as(u64, self.len) * 3);
        }
    };
}

const testing = std.testing;

const TestPlace = extern struct {
    key: u32 = 0,
    value: u32 = 0,

    pub const free: TestPlace = .{};

    pub inline fn isFree(self: TestPlace) bool {
        return self.key == 0;
    }

    pub inline fn home(self: TestPlace) u32 {
        return homeOf(self.key);
    }

    // Few distinct first choices, so that keys run into each other's, some of them round the end.
    fn homeOf(key: u32) u32 {
        return (key % 7) *% 0x4925_2493 -% 3;
    }

    const Is = struct {
        key: u32,
        pub inline fn is(self: Is, place: *const TestPlace) bool {
            return self.key == place.key;
        }
    };
};

test "a key is found where the table has it, and one it has not is not, while keys come and go" {
    var table: PlaceTable(TestPlace) = .{};
    defer table.deinit(testing.allocator);
    var model: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer model.deinit(testing.allocator);
    try testing.expectEqual(null, table.find(TestPlace.homeOf(1), TestPlace.Is{ .key = 1 }));
    var random: std.Random.DefaultPrng = .init(667);
    for (0..20_000) |i| {
        const step: u32 = @intCast(i);
        // The number of keys goes up to a hundred and down again.
        const few = (step / 2_000) % 2 == 1;
        const key = random.random().uintLessThan(u32, 200) + 1;
        const hash = TestPlace.homeOf(key);
        if (random.random().uintLessThan(u32, 4) < @as(u32, if (few) 1 else 3)) {
            const place = try table.findOrFree(testing.allocator, hash, TestPlace.Is{ .key = key });
            try testing.expectEqual(model.contains(key), !place.isFree());
            const new = place.isFree();
            place.* = .{ .key = key, .value = step };
            if (new) table.took(place);
            try model.put(testing.allocator, key, step);
        } else {
            const place = table.find(hash, TestPlace.Is{ .key = key });
            try testing.expectEqual(model.remove(key), place != null);
            if (place) |found| table.remove(found);
        }
        if (step % 1_000 == 999 and table.count * 4 < table.len and table.len > 8) try table.resize(testing.allocator, table.len / 2);
        const asked = random.random().uintLessThan(u32, 200) + 1;
        const place = table.find(TestPlace.homeOf(asked), TestPlace.Is{ .key = asked });
        try testing.expectEqual(model.get(asked), if (place) |found| found.value else null);
        try testing.expectEqual(model.count(), table.count);
        if (step % 100 == 0) try testing.expect(table.isSound());
    }
}

test "a table grows for a new key and not for one it has, and one emptied keeps few places" {
    var table: PlaceTable(TestPlace) = .{};
    defer table.deinit(testing.allocator);
    for (1..7) |key| {
        const place = try table.findOrFree(testing.allocator, TestPlace.homeOf(@intCast(key)), TestPlace.Is{ .key = @intCast(key) });
        place.* = .{ .key = @intCast(key) };
        table.took(place);
    }
    try testing.expectEqual(8, table.len);
    _ = try table.findOrFree(testing.failing_allocator, TestPlace.homeOf(3), TestPlace.Is{ .key = 3 });
    try testing.expectError(error.OutOfMemory, table.findOrFree(testing.failing_allocator, TestPlace.homeOf(7), TestPlace.Is{ .key = 7 }));
    try testing.expect(table.isSound());
    _ = try table.findOrFree(testing.allocator, TestPlace.homeOf(7), TestPlace.Is{ .key = 7 });
    try testing.expectEqual(16, table.len);
    // Left free: no key more.
    try testing.expectEqual(6, table.count);
    table.clear(testing.allocator, 16);
    try testing.expectEqual(16, table.len);
    try testing.expectEqual(null, table.find(TestPlace.homeOf(3), TestPlace.Is{ .key = 3 }));
    table.clear(testing.allocator, 8);
    try testing.expectEqual(0, table.len);
}
