//! record_pool.zig (lane evt657 round 6, GitHub #658): an agent's records of
//! one kind, taken from its heap a block at a time.

const std = @import("std");
const testing = std.testing;
const RecordPool = @import("v8").record_pool.RecordPool;

const Record = struct { value: u64 = 7, other: u8 = 1 };
const Pool = RecordPool(Record, 8, .{});

test "evt657 r6: one record at a time makes one block, for as long as the pool lives" {
    var heap = testing.FailingAllocator.init(testing.allocator, .{});
    var pool: Pool = .{};
    for (0..1000) |i| {
        const record = try pool.take(heap.allocator());
        // Blank the first time, and as it was given back from then on.
        try testing.expectEqual(@as(u64, if (i == 0) 7 else 9), record.value);
        record.value = 9;
        Pool.give(record);
    }
    // And two of them, one block's records and one more, over and over.
    var first: [8]*Record = undefined;
    for (&first) |*record| record.* = try pool.take(heap.allocator());
    try testing.expectEqual(@as(usize, 1), heap.allocations);
    for (0..1000) |_| Pool.give(try pool.take(heap.allocator()));
    try testing.expectEqual(@as(usize, 2), heap.allocations);
    for (first) |record| Pool.give(record);
    pool.end();
    try testing.expectEqual(heap.allocations, heap.deallocations);
}

test "evt657 r6: records taken and given back at random are one taker's each, and empty blocks go back to the heap" {
    var heap = testing.FailingAllocator.init(testing.allocator, .{});
    var pool: Pool = .{};
    var held: std.ArrayList(*Record) = .empty;
    defer held.deinit(testing.allocator);
    var prng = std.Random.DefaultPrng.init(657);
    const random = prng.random();
    for (0..20_000) |step| {
        // It grows for a while, then shrinks, and again.
        const grows = (step / 2500) % 2 == 0;
        if (held.items.len == 0 or random.uintLessThan(u8, 10) < @as(u8, if (grows) 7 else 3)) {
            const record = try pool.take(heap.allocator());
            record.value = step;
            record.other = @truncate(step);
            try held.append(testing.allocator, record);
        } else {
            const at = random.uintLessThan(usize, held.items.len);
            const record = held.swapRemove(at);
            // Nobody else wrote on it.
            try testing.expectEqual(@as(u8, @truncate(record.value)), record.other);
            Pool.give(record);
        }
        const blocks = heap.allocations - heap.deallocations;
        try testing.expect(blocks * 8 >= held.items.len);
    }
    for (held.items) |record| {
        try testing.expectEqual(@as(u8, @truncate(record.value)), record.other);
        Pool.give(record);
    }
    // One block stays for the next record.
    try testing.expectEqual(@as(usize, 1), heap.allocations - heap.deallocations);
    pool.end();
    try testing.expectEqual(heap.allocations, heap.deallocations);
}

test "evt657 r6: a record in use outlives its pool, and its block goes with the last of them" {
    var heap = testing.FailingAllocator.init(testing.allocator, .{});
    var kept: [12]*Record = undefined;
    {
        var pool: Pool = .{};
        for (&kept, 0..) |*record, i| {
            record.* = try pool.take(heap.allocator());
            record.*.value = i;
        }
        Pool.give(kept[0]);
        // Two blocks: one was full until now, one never was.
        pool.end();
    }
    try testing.expectEqual(@as(usize, 2), heap.allocations - heap.deallocations);
    for (kept[1..], 1..) |record, i| {
        try testing.expectEqual(@as(u64, i), record.value);
        Pool.give(record);
    }
    try testing.expectEqual(heap.allocations, heap.deallocations);
}

test "evt657 r6: a pool that cannot have a block says so, and gives records again once it can" {
    var heap = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    var pool: Pool = .{};
    defer pool.end();
    var held: [8]*Record = undefined;
    for (&held) |*record| record.* = try pool.take(heap.allocator());
    try testing.expectError(error.OutOfMemory, pool.take(heap.allocator()));
    Pool.give(held[3]);
    held[3] = try pool.take(heap.allocator());
    for (held) |record| Pool.give(record);
}
