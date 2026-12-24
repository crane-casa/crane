//! The wrapper cache's pool of records, alone (lane wrap1 b3's pool; moved here by lane wrap2).
//!
//! The cache issues its 40-byte records from 1 KB chunks of its own (wrapper_cache.zig `Chunk`): a record finds
//! its cache by masking its address, a chunk nothing uses goes back to the allocator, and one chunk with room
//! stays so that a wrapper made and dropped at a chunk's edge does not allocate each time. These two tests were
//! written inside wrapper_cache.zig, where no test is ever collected (build.zig, "V8 engine tests": only
//! tests/**/*_test.zig is), so they had never run. They need no engine: the records are never attached to a
//! wrapper and never enter the cache's map. What the pool does under real collections is
//! tests/v8/wrap1_platform_anchor_test.zig ("the cache's pool of records gives its memory back ...").

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const test_process = @import("test_process.zig");
const WrapperCache = v8.WrapperCache;

/// A cache no realm owns, on a context that is never read.
const Fixture = struct {
    context_word: u32 = 42,

    fn context(self: *Fixture) *v8.Context {
        return @ptrCast(&self.context_word);
    }
};

/// Stand-ins for instances: slots of the standalone Browser's heap, which is who knows a slot's stamp
/// (runtime.SlabAllocator.generationOf). Only the stamp is read, and nothing of an instance is called.
const stand_in: runtime.VTable = .{ .name = "StandIn", .deinit = null, .methods_ptr = &no_methods };
const no_methods: u8 = 0;

test "a wrapper cache with no record begins and ends" {
    test_process.start();
    var fixture: Fixture = .{};
    var cache = try WrapperCache.init(testing.allocator, fixture.context());
    defer cache.deinit();

    try testing.expectEqual(@as(usize, 0), cache.size());
    try testing.expectEqual(@as(usize, 0), cache.chunk_count);
}

test "the pool issues 40-byte records that find their cache, takes them back, and gives its spare chunks to the allocator" {
    test_process.start();
    var fixture: Fixture = .{};
    var cache = try WrapperCache.init(testing.allocator, fixture.context());
    defer cache.deinit();

    try testing.expectEqual(@as(usize, 40), @sizeOf(v8.wrapper_cache_mod.Cell));
    const per_chunk = WrapperCache.records_per_chunk;
    try testing.expect(per_chunk >= 16);

    // Two chunks' worth and one more: three chunks.
    const count = 2 * per_chunk + 1;
    const slab = &runtime.BrowserScope.standalone().?.slab;
    var slots: [count]*runtime.Instance = undefined;
    for (&slots, 0..) |*slot, i| {
        errdefer for (slots[0..i]) |made| slab.free(made);
        slot.* = try slab.alloc(&stand_in);
    }
    defer for (slots) |slot| slab.free(slot);
    var cells: [count]*v8.wrapper_cache_mod.Cell = undefined;
    for (slots, &cells) |slot, *cell| {
        cell.* = try cache.allocRecordForTest(slot, 7);
        try testing.expect(cache.ownsRecordForTest(cell.*));
        try testing.expect(cell.*.bits.in_use and cell.*.bits.boxed);
        try testing.expectEqual(@as(u32, 7), cell.*.fresh);
        try testing.expect(cell.*.instance == slot);
    }
    try testing.expectEqual(@as(usize, 3), cache.chunk_count);
    // Every record is its own.
    for (cells, 0..) |cell, i| {
        for (cells[i + 1 ..]) |other| try testing.expect(cell != other);
    }

    for (cells) |cell| cache.freeRecordForTest(cell);
    // The chunks nothing uses went back to the allocator; one stays, and records are issued from it.
    try testing.expectEqual(@as(usize, 1), cache.chunk_count);
    try testing.expect(cache.poolIsOneOpenChunkForTest());

    // A freed record is issued again before the pool grows.
    const again = try cache.allocRecordForTest(slots[0], 0);
    try testing.expectEqual(cells[cells.len - 1], again);
    try testing.expectEqual(@as(u32, 0), again.fresh);
    try testing.expectEqual(@as(usize, 1), cache.chunk_count);
    cache.freeRecordForTest(again);

    // A walk that frees records gives no chunk back until it ends.
    for (slots, &cells) |slot, *cell| cell.* = try cache.allocRecordForTest(slot, 0);
    try testing.expectEqual(@as(usize, 3), cache.chunk_count);
    cache.beginPoolWalkForTest();
    for (cells) |cell| cache.freeRecordForTest(cell);
    try testing.expectEqual(@as(usize, 3), cache.chunk_count);
    cache.endPoolWalkForTest();
    try testing.expectEqual(@as(usize, 1), cache.chunk_count);
    try testing.expect(cache.poolIsOneOpenChunkForTest());
}

test "the pool keeps as many empty chunks for the next records as it took since the last collection, and no longer than the next one" {
    test_process.start();
    var fixture: Fixture = .{};
    var counting = std.testing.FailingAllocator.init(testing.allocator, .{});
    var cache = try WrapperCache.init(counting.allocator(), fixture.context());
    defer cache.deinit();
    const count = 3 * WrapperCache.records_per_chunk;
    const slab = &runtime.BrowserScope.standalone().?.slab;
    var slots: [count]*runtime.Instance = undefined;
    for (&slots, 0..) |*slot, i| {
        errdefer for (slots[0..i]) |made| slab.free(made);
        slot.* = try slab.alloc(&stand_in);
    }
    defer for (slots) |slot| slab.free(slot);
    var cells: [count]*v8.wrapper_cache_mod.Cell = undefined;

    // A burst, and the collection that ends it: its three chunks may wait.
    for (slots, &cells) |slot, *cell| cell.* = try cache.allocRecordForTest(slot, 0);
    cache.turnOverForTest();
    for (cells) |cell| cache.freeRecordForTest(cell);
    try testing.expectEqual(@as(usize, 1), cache.chunk_count);
    try testing.expectEqual(@as(usize, 2), cache.waitingChunksForTest());

    // The next bursts of its length ask the allocator for nothing and give it nothing back.
    const asked = counting.allocations;
    const given = counting.deallocations;
    for (0..3) |_| {
        for (slots, &cells) |slot, *cell| {
            cell.* = try cache.allocRecordForTest(slot, 7);
            try testing.expect(cell.*.instance == slot and cell.*.fresh == 7 and cell.*.bits.in_use);
        }
        for (cells, 0..) |cell, i| for (cells[i + 1 ..]) |other| try testing.expect(cell != other);
        try testing.expectEqual(@as(usize, 0), cache.waitingChunksForTest());
        cache.turnOverForTest();
        for (cells) |cell| cache.freeRecordForTest(cell);
        try testing.expectEqual(@as(usize, 2), cache.waitingChunksForTest());
    }
    try testing.expectEqual(asked, counting.allocations);
    try testing.expectEqual(given, counting.deallocations);

    // A page that makes no more: they go back at the next collection.
    cache.turnOverForTest();
    try testing.expectEqual(@as(usize, 0), cache.waitingChunksForTest());
    try testing.expectEqual(given + 2, counting.deallocations);
    // And the collection after that lets none wait.
    for (slots, &cells) |slot, *cell| cell.* = try cache.allocRecordForTest(slot, 0);
    for (cells) |cell| cache.freeRecordForTest(cell);
    try testing.expectEqual(@as(usize, 0), cache.waitingChunksForTest());
    try testing.expectEqual(@as(usize, 1), cache.chunk_count);
}
