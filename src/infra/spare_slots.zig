//! When a table that was large gives slots back, and how many it keeps: one rule for every table of Crane's that a burst
//! of entries can leave long and nearly empty (the timers' maps and heaps in runtime.native_timer, the tables of names and
//! of attribute values in dom).
//!
//! A std hash map never gets smaller by itself, and nor does a list: a page that had 5,000 timers for a moment has 8,192
//! slots for good, which cost memory, and time wherever the table is walked.
//!
//! The rule has two halves that belong together, so they are here together:
//! - a table is too long where at most one slot in `few` is in use;
//! - it gets as many slots as leave it between a quarter and a half full.
//! So the new table is at most half as long as the old one, and from there it takes half as many entries again as it has
//! before it grows (std's map at 80 %, dom's PlaceTable at 75 %), and more than half of them have to go before it is too
//! long again: no two calls after one another rebuild it twice, whatever they are.

const std = @import("std");
const Allocator = std.mem.Allocator;
const hot = @import("invariant").hot;

/// No table gets shorter than this, nor is one of this length or less touched: a page has a few timers and a few dozen names
/// at any time, and those come and go.
pub const least = 64;

/// A table is too long where at most one slot in this many is in use. From a count of December 30, 2026 on 47 recorded public pages, each
/// loaded and then used as a person begins to: 123 maps of timers with 2.8 million timers that came or went, 757 at once at the
/// most. For each 1,000 of them, the entries that went to a shorter table or to a longer one after it, and the slots that a map had on
/// average (of which 342 were in use):
///
/// | one in      | moved | slots |
/// | 4           | 13.7  | 687   |
/// | 6           | 9.2   | 690   |
/// | 8           | 7.4   | 692   |
/// | 16          | 5.9   | 698   |
/// | never given back | 5.5 | 703 |
///
/// Those pages have no large burst, so they say what the rule costs a page that needs none: with eight a third more than nothing, a
/// move for every 500 timers. What it is for is the page that has one: 5,000 timers leave 8,192 slots, and the next timer 64.
pub const few = 8;

/// Whether a table with `live` entries in `slots` is too long: asked at every entry that comes or goes, and hardly ever so.
pub fn isTooLong(live: usize, slots: usize) callconv(hot) bool {
    return slots > least and live <= slots / few;
}

/// How many slots one that is too long is to have instead, a power of two.
pub noinline fn slotsFor(live: usize) usize {
    return std.math.ceilPowerOfTwoAssert(usize, @max(least, live * 2));
}

/// Put the entries of `map`, a pointer to an unmanaged std hash map whose context has no state, into a shorter table where it is too long. Whether it
/// did: then the map has no tombstones, and no pointer into it holds. Without memory for the new table it stays as it is.
pub fn giveBack(map: anytype, allocator: Allocator) callconv(hot) bool {
    return isTooLong(map.count(), map.capacity()) and shorten(map, allocator);
}

noinline fn shorten(map: anytype, allocator: Allocator) bool {
    const Map = @typeInfo(@TypeOf(map)).pointer.child;
    const slots = slotsFor(map.count());
    var shorter: Map = .empty;
    // (std takes a number of entries: as many as fill 80 % of the slots, less one for its rounding up.)
    shorter.ensureTotalCapacity(allocator, @intCast(slots * 4 / 5 - 1)) catch return false;
    var entries = map.iterator();
    while (entries.next()) |entry| shorter.putAssumeCapacityNoClobber(entry.key_ptr.*, entry.value_ptr.*);
    map.deinit(allocator);
    map.* = shorter;
    return true;
}

const testing = std.testing;

test "a table that is too long gets at most half its slots, with room for half as many entries again, and is well then" {
    for ([_]usize{ 64, 128, 256, 1024, 8192, 1 << 20 }) |slots| {
        var step: usize = 1;
        var live: usize = 0;
        while (live <= slots) : (live += step) {
            step = @max(1, live / 16);
            if (!isTooLong(live, slots)) {
                try testing.expect(slots == least or live * few > slots);
                continue;
            }
            const instead = slotsFor(live);
            try testing.expect(std.math.isPowerOfTwo(instead) and instead >= least and instead * 2 <= slots);
            // Neither one that comes nor one that goes rebuilds it again: it is not full (a table grows at 75 % or more), nor too long.
            try testing.expect((live + live / 2) * 4 <= instead * 3);
            try testing.expect(!isTooLong(live, instead));
            if (live > 0) try testing.expect(!isTooLong(live - 1, instead));
        }
    }
}

test "after a burst a map has its slots given back, and keeps its entries" {
    var map: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer map.deinit(testing.allocator);
    for (0..5_000) |i| try map.put(testing.allocator, @intCast(i), @intCast(i * 3));
    try testing.expectEqual(8192, map.capacity());
    try testing.expect(!giveBack(&map, testing.allocator));
    var shortened: usize = 0;
    for (3..5_000) |i| {
        try testing.expect(map.remove(@intCast(i)));
        shortened += @intFromBool(giveBack(&map, testing.allocator));
    }
    try testing.expectEqual(least, map.capacity());
    // From 8,192 to 64: each time at most half as many, so seven times at the most.
    try testing.expect(shortened <= 7);
    for (0..3) |i| try testing.expectEqual(@as(?u32, @intCast(i * 3)), map.get(@intCast(i)));
}

test "whatever comes and goes, moving entries to shorter tables costs less than one move for each that came or went" {
    var random: std.Random.DefaultPrng = .init(2343);
    var map: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer map.deinit(testing.allocator);
    var next: u32 = 0;
    var first: u32 = 0;
    var operations: usize = 0;
    var moved: usize = 0;
    // To and fro between a few entries and many, by steps of every size, around each of the borders.
    for (0..400) |_| {
        const wanted = @as(u32, 1) << random.random().uintLessThan(u5, 13);
        const to = wanted + random.random().uintLessThan(u32, wanted);
        while (next - first < to) : (next += 1) {
            try map.put(testing.allocator, next, {});
            operations += 1;
        }
        while (next - first > to) : (first += 1) {
            try testing.expect(map.remove(first));
            operations += 1;
            if (giveBack(&map, testing.allocator)) moved += map.count();
        }
        try testing.expectEqual(next - first, map.count());
        try testing.expect(map.capacity() <= @max(least, few * map.count()));
    }
    try testing.expect(moved < operations);
}

test "without memory for a shorter table the map stays as it is" {
    var map: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer map.deinit(testing.allocator);
    for (0..1_000) |i| try map.put(testing.allocator, @intCast(i), {});
    for (5..1_000) |i| _ = map.remove(@intCast(i));
    const slots = map.capacity();
    try testing.expect(!giveBack(&map, testing.failing_allocator));
    try testing.expectEqual(slots, map.capacity());
    for (0..5) |i| try testing.expect(map.contains(@intCast(i)));
    try testing.expect(giveBack(&map, testing.allocator));
    for (0..5) |i| try testing.expect(map.contains(@intCast(i)));
}
