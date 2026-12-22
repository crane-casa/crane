//! A look-up in a std hash map, in line, for a call that does little else (lane sel667, GitHub #595).
//!
//! `document.getElementById(id)` is two look-ups: the text's number, by its bytes, and the element with that number. std's
//! own (`HashMapUnmanaged.getIndex`) asks three questions of each place it passes - is it free, is it used, is it this key's
//! - and is a function of its own for a compare as large as the texts': 96 instructions where this one's first place takes
//! 20. The three browsers' tables are their own too, probed in line at each use (Blink's WTF HashTable::Lookup, WebKit's
//! HashTable::inlineLookup, Gecko's PLDHashTable::Search).
//!
//! It reads the map std made and changes nothing in it: the layout is the types' own, and what this file knows beside them -
//! a place is a byte that is 0 when free - is asserted here.
const std = @import("std");

/// The place in `map`, a pointer to a `std.HashMapUnmanaged`, of the key whose hash is `hash` and that `wanted.is(key)` says
/// is the one. Null: the map has none.
pub inline fn placeOf(map: anytype, hash: u64, wanted: anytype) ?usize {
    const Map = @typeInfo(@TypeOf(map)).pointer.child;
    const State = @typeInfo(@typeInfo(@FieldType(Map, "metadata")).optional.child).pointer.child;
    comptime std.debug.assert(@sizeOf(State) == 1 and @as(u8, @bitCast(State{})) == 0);
    if (map.metadata == null) return null;
    const places = @call(.always_inline, Map.keyIterator, .{map.*});
    const states: [*]const u8 = @ptrCast(places.metadata);
    const used: u8 = @bitCast(State{ .fingerprint = State.takeFingerprint(hash), .used = 1 });
    const mask = places.len - 1;
    var at: usize = @as(usize, @truncate(hash)) & mask;
    // It ends at a free place; the count is for a table that has none.
    for (0..places.len) |_| {
        const state = states[at];
        if (state == used and wanted.is(places.items[at])) return at;
        if (state == 0) return null;
        at = (at + 1) & mask;
    }
    return null;
}

/// The key in the place `placeOf` found.
pub inline fn keyAt(map: anytype, place: usize) @FieldType(@typeInfo(@TypeOf(map)).pointer.child.KV, "key") {
    const Map = @typeInfo(@TypeOf(map)).pointer.child;
    return @call(.always_inline, Map.keyIterator, .{map.*}).items[place];
}

/// Where the value is of the key in the place `placeOf` found.
pub inline fn valueAt(map: anytype, place: usize) *@FieldType(@typeInfo(@TypeOf(map)).pointer.child.KV, "value") {
    const Map = @typeInfo(@TypeOf(map)).pointer.child;
    return &@call(.always_inline, Map.valueIterator, .{map.*}).items[place];
}

const testing = std.testing;

test "a key is found where the map has it, and one it has not is not, while keys come and go" {
    const Context = struct {
        // Few distinct places, so that keys run into each other's.
        pub fn hash(_: @This(), key: u32) u64 {
            return @as(u64, key % 97) *% 0x9E3779B97F4A7C15;
        }
        pub fn eql(_: @This(), a: u32, b: u32) bool {
            return a == b;
        }
    };
    const Is = struct {
        key: u32,
        inline fn is(self: @This(), key: u32) bool {
            return self.key == key;
        }
    };
    var map: std.HashMapUnmanaged(u32, u64, Context, 80) = .empty;
    defer map.deinit(testing.allocator);
    try testing.expectEqual(null, placeOf(&map, 1, Is{ .key = 1 }));
    var random: std.Random.DefaultPrng = .init(667);
    for (0..4_000) |step| {
        const key = random.random().uintLessThan(u32, 300);
        if (random.random().boolean()) try map.put(testing.allocator, key, step) else _ = map.remove(key);
        const asked = random.random().uintLessThan(u32, 300);
        const place = placeOf(&map, Context.hash(.{}, asked), Is{ .key = asked });
        const known = map.getEntry(asked);
        try testing.expectEqual(known != null, place != null);
        if (known) |entry| {
            try testing.expectEqual(asked, keyAt(&map, place.?));
            try testing.expectEqual(entry.value_ptr, valueAt(&map, place.?));
        }
    }
}
