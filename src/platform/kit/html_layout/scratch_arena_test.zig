//! The layout's arena (scratch_arena.zig): what it has given out stays apart, and what it
//! keeps and gives back.

const std = @import("std");
const testing = std.testing;
const Arena = @import("scratch_arena.zig").Arena;

test "what an arena has given out is aligned, stays where it is and stays apart" {
    var arena: Arena = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    const Given = struct { bytes: []u8, value: u8 };
    for (0..20) |_| {
        var given: std.ArrayList(Given) = .empty;
        defer given.deinit(testing.allocator);
        for (0..400) |n| {
            const value: u8 = @truncate(n);
            const len = 1 + random.uintLessThan(usize, if (n % 50 == 0) 9000 else 90);
            switch (random.uintLessThan(u8, 6)) {
                // Longer or shorter, where it can stay.
                0 => if (given.items.len > 0) {
                    const last = &given.items[given.items.len - 1];
                    const before = last.bytes.len;
                    if (!allocator.resize(last.bytes, len)) continue;
                    last.bytes.len = len;
                    if (len > before) @memset(last.bytes[before..], last.value);
                },
                // Freed: the last one's place is another's then.
                1 => if (given.pop()) |last| allocator.free(last.bytes),
                2 => {
                    const bytes = std.mem.sliceAsBytes(try allocator.alignedAlloc(u64, .@"64", len));
                    try testing.expect(std.mem.isAligned(@intFromPtr(bytes.ptr), 64));
                    @memset(bytes, value);
                    try given.append(testing.allocator, .{ .bytes = bytes, .value = value });
                },
                else => {
                    const bytes = try allocator.alloc(u8, len);
                    @memset(bytes, value);
                    try given.append(testing.allocator, .{ .bytes = bytes, .value = value });
                },
            }
        }
        for (given.items) |own| for (own.bytes) |byte| try testing.expectEqual(own.value, byte);
        try testing.expect(arena.reset(.{ .retain_with_limit = random.uintLessThan(usize, 20000) }));
    }
}

test "an arena keeps no more than it is told, in one piece" {
    var arena: Arena = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try testing.expect(arena.reset(.retain_capacity));
    try testing.expectEqual(0, arena.queryCapacity());
    for (0..100) |_| _ = try allocator.alloc(u64, 100);
    try testing.expect(arena.queryCapacity() >= 80000);
    try testing.expect(arena.reset(.{ .retain_with_limit = 1000 }));
    try testing.expectEqual(1000, arena.queryCapacity());
    // (The same memory again and again: a layout asks for nothing else once it has some.)
    const first = try allocator.alloc(u8, 1000);
    try testing.expect(arena.reset(.{ .retain_with_limit = 1000 }));
    try testing.expectEqual(first.ptr, (try allocator.alloc(u8, 1000)).ptr);
    try testing.expectEqual(1000, arena.queryCapacity());
    try testing.expect(arena.reset(.free_all));
    try testing.expectEqual(0, arena.queryCapacity());
}

test "a list that is the last one in an arena grows where it is" {
    var arena: Arena = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // (Room for a list half as long again as what it is to have, which is how one grows.)
    allocator.free(try allocator.alloc(u8, 16384));
    var list: std.ArrayList(u32) = .empty;
    try list.append(allocator, 0);
    const begins = list.items.ptr;
    for (1..900) |n| try list.append(allocator, @intCast(n));
    try testing.expectEqual(begins, list.items.ptr);
    for (list.items, 0..) |value, n| try testing.expectEqual(n, value);
}

test "an arena without memory says so, and goes on when there is some" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 1 });
    var arena: Arena = .init(failing.allocator());
    defer arena.deinit();
    const allocator = arena.allocator();
    const kept = try allocator.alloc(u8, 40);
    @memset(kept, 7);
    try testing.expectError(error.OutOfMemory, allocator.alloc(u8, 4000));
    try testing.expectError(error.OutOfMemory, allocator.alloc(u8, std.math.maxInt(usize) - 8));
    for (kept) |byte| try testing.expectEqual(7, byte);
    failing.fail_index = std.math.maxInt(usize);
    @memset(try allocator.alloc(u8, 4000), 1);
    for (kept) |byte| try testing.expectEqual(7, byte);
    // A reset that finds no memory for what it is to keep has none, and the arena is as good as new.
    failing.fail_index = failing.alloc_index;
    try testing.expect(!arena.reset(.retain_capacity));
    try testing.expectEqual(0, arena.queryCapacity());
    failing.fail_index = std.math.maxInt(usize);
    @memset(try allocator.alloc(u8, 100), 1);
}
