//! An isolated world's table of wrapper records (src/runtime/engines/v8/world_records.zig) stays cheap to miss in and
//! gives its memory back, however many wrappers came and went.
//!
//! It was every realm's until lane bind621 (GitHub #663) gave the main world's record a word of its object, and these
//! are the pins that lanes wrappercache1 and retain1 learned from the main world's churn: std's map deletes by tombstone
//! and never counts one against its load, so a page that makes and drops wrappers - keys the map never sees again - left
//! no free slot and every miss walked the whole table (Browser.deinit took 1.5 s of gc_bench's append/remove); and it
//! never gets smaller, so one row of Events kept 65,536 slots, 1.1 MB, for the realm's life.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const tombstones = @import("webidl").utils.tombstones;
const Cell = v8.wrapper_cache_mod.Cell;
const WorldRecords = v8.wrapper_cache_mod.WorldRecords;

/// Records whose instances are addresses nobody reads: each new one is a key no earlier one was.
const Maker = struct {
    records: WorldRecords = .{},
    made: usize = 0,

    fn end(self: *Maker) void {
        self.records.deinit(testing.allocator);
    }

    fn cell(self: *Maker) Cell {
        self.made += 1;
        return .{ .wrapper = null, .instance = @ptrFromInt(0x10_0000_0000 + self.made * 32), .stamp = .{ .generation = 1 } };
    }

    fn put(self: *Maker, entry: *Cell) !void {
        try self.records.reserve(testing.allocator);
        self.records.put(entry);
    }

    /// `cells.len` wrappers made and collected: as many tombstones, and a collection epoch over.
    fn burst(self: *Maker, cells: []Cell) !void {
        for (cells) |*entry| {
            entry.* = self.cell();
            try self.put(entry);
        }
        for (cells) |*entry| self.records.remove(entry);
        self.records.endEpoch();
        self.records.shrinkIfSparse(testing.allocator);
    }
};

/// What a lookup of an absent key costs in `map`, read off std's slot metadata (one byte a slot; zero is a free slot -
/// tombstones.slotCounts reads it the same way): the slots a probe from each start visits before it meets a free one,
/// averaged over the starts. A table with no free slot left costs its whole capacity per miss.
fn meanMissProbe(map: anytype) f64 {
    const capacity = map.capacity();
    if (capacity == 0) return 0;
    const metadata: [*]const u8 = @ptrCast(map.unmanaged.metadata.?);
    const first_free = std.mem.indexOfScalar(u8, metadata[0..capacity], 0) orelse return @floatFromInt(capacity);
    // Each run of r slots that are not free costs r + (r - 1) + ... + 1 over its starts; a free slot costs nothing.
    var total: u64 = 0;
    var run: u64 = 0;
    var k: usize = 1;
    while (k <= capacity) : (k += 1) {
        if (metadata[(first_free + k) % capacity] == 0) {
            total += run * (run + 1) / 2;
            run = 0;
        } else run += 1;
    }
    return @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(capacity));
}

// What the guard leaves a miss to pay. At each insert at least half the unused slots are free, and the map is at most 80%
// full, so at least a tenth of the slots stay free from then on: a linear-probing miss then costs about
// (1 + 1/(1 - 0.9)^2) / 2 = 50 slots at worst, a few when the table is mostly empty. Without the guard it reaches the
// capacity - every slot.
const miss_probe_bound: f64 = 64;

test "records put and taken out, round after round, for objects never seen before, leave a miss cheap" {
    var maker: Maker = .{};
    defer maker.end();
    const cells = try testing.allocator.alloc(Cell, 2048);
    defer testing.allocator.free(cells);
    for (0..24) |round| {
        for (cells, 0..) |*entry, i| {
            entry.* = maker.cell();
            try maker.put(entry);
            if (i == 0 and round > 0) {
                const counts = tombstones.slotCounts(&maker.records.map);
                try testing.expect(counts.halfOfUnusedFree());
            }
        }
        for (cells) |*entry| maker.records.remove(entry);
    }
    try testing.expect(meanMissProbe(&maker.records.map) <= miss_probe_bound);
}

test "a record is its instance's, before and after a rehash, until it is removed" {
    var maker: Maker = .{};
    defer maker.end();
    var kept = maker.cell();
    try maker.put(&kept);
    var churn: [512]Cell = undefined;
    // Churn until a `reserve` rehashes in place: the guard's count starts again.
    var rounds: usize = 0;
    while (true) : (rounds += 1) {
        if (rounds == 64) return error.TestNeverReachedTheRehash;
        const before = maker.records.guard.removals;
        for (&churn) |*entry| {
            entry.* = maker.cell();
            try maker.put(entry);
        }
        const rehashed = maker.records.guard.removals < before;
        for (&churn) |*entry| maker.records.remove(entry);
        if (rehashed) break;
    }
    try testing.expectEqual(@as(?*Cell, &kept), maker.records.get(kept.instance));
    maker.records.remove(&kept);
    try testing.expectEqual(@as(?*Cell, null), maker.records.get(kept.instance));
}

test "the table comes down after a burst once two epochs had none, and at once from above the floor" {
    var maker: Maker = .{};
    defer maker.end();
    const cells = try testing.allocator.alloc(Cell, 120_000);
    defer testing.allocator.free(cells);
    var stays: [5]Cell = undefined;
    for (&stays) |*entry| {
        entry.* = maker.cell();
        try maker.put(entry);
    }
    // Up to the floor: the epoch that ends held the burst, so nothing is rebuilt yet; the next two held none. One of
    // them says nothing: a full collection right after a young one ends an epoch a loop had no time to fill (str652).
    try maker.burst(cells[0..30_000]);
    const peak = maker.records.map.capacity();
    try testing.expectEqual(WorldRecords.shrink_floor, peak);
    try maker.burst(cells[0..16]);
    try testing.expectEqual(peak, maker.records.map.capacity());
    try maker.burst(cells[0..16]);
    try testing.expect(maker.records.map.capacity() <= 1024);
    // Above it: rebuilt as soon as an eighth or less is in use.
    try maker.burst(cells);
    try testing.expect(maker.records.map.capacity() <= WorldRecords.shrink_floor);
    for (&stays) |*entry| try testing.expectEqual(@as(?*Cell, entry), maker.records.get(entry.instance));
}

test "a make-and-drop loop does not rebuild its table at each collection" {
    var maker: Maker = .{};
    defer maker.end();
    const cells = try testing.allocator.alloc(Cell, 26_214);
    defer testing.allocator.free(cells);
    try maker.burst(cells);
    const shrinks = maker.records.shrinks;
    for (0..12) |_| try maker.burst(cells);
    try testing.expectEqual(shrinks, maker.records.shrinks);
}

test "the host's critical notice brings the table down at once: a world that goes quiet after a burst never ends two quiet epochs" {
    var maker: Maker = .{};
    defer maker.end();
    const cells = try testing.allocator.alloc(Cell, 60_000);
    defer testing.allocator.free(cells);
    var stays: [5]Cell = undefined;
    for (&stays) |*entry| {
        entry.* = maker.cell();
        try maker.put(entry);
    }
    // At the floor, and past it (60,000 fill over 65,536 slots' load): one collection takes the burst, and nothing after it.
    for ([_]usize{ 30_000, 60_000 }) |size| {
        for (cells[0..size]) |*entry| {
            entry.* = maker.cell();
            try maker.put(entry);
        }
        for (cells[0..size]) |*entry| maker.records.remove(entry);
        maker.records.endEpoch();
        try testing.expect(maker.records.map.capacity() >= WorldRecords.shrink_floor);
        maker.records.giveBackSlots(testing.allocator);
        try testing.expect(maker.records.map.capacity() <= 1024);
        for (&stays) |*entry| try testing.expectEqual(@as(?*Cell, entry), maker.records.get(entry.instance));
    }
}

test "a table of a handful of records is not rebuilt at its own size: not at each record freed, not at a notice, which returns" {
    var maker: Maker = .{};
    defer maker.end();
    var cells: [60]Cell = undefined;
    // Three epochs: the burst's, and two quiet ones.
    try maker.burst(&cells);
    for (0..3) |_| try maker.burst(cells[0..4]);
    try testing.expectEqual(@as(u32, 128), maker.records.map.capacity());
    const shrinks = maker.records.shrinks;
    for (0..20) |_| try maker.burst(cells[0..4]);
    maker.records.giveBackSlots(testing.allocator);
    maker.records.giveBackSlots(testing.allocator);
    try testing.expectEqual(shrinks, maker.records.shrinks);
    try testing.expectEqual(@as(u32, 128), maker.records.map.capacity());
}

test "meanMissProbe: an empty table costs nothing per miss, a loaded one some slots but fewer than its capacity" {
    var map: std.AutoHashMap(usize, void) = .init(testing.allocator);
    defer map.deinit();
    try testing.expectEqual(@as(f64, 0), meanMissProbe(&map));
    for (0..1000) |i| try map.put(i, {});
    const mean = meanMissProbe(&map);
    try testing.expect(mean > 0 and mean < @as(f64, @floatFromInt(map.capacity())));
}
