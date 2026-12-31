//! What `std.mem.Allocator.free` writes over a block and nothing else does (GitHub #1124). std's fill, 0xaa, goes where the
//! engine's heap writes over the block itself in the same call or where its maker writes all of it. In a release build two
//! blocks have nobody else: text that is given back, which the heap neither clears nor checks, so a page's old text would stay
//! in it until the block is issued again; and the part of a block of pointers behind its first KiB. A list that drops items is
//! the third (tests/infra/dropping_test.zig).
//!
//! These free through the allocator that all code has, on a heap as a release has it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const heap = runtime.heap;

const fill = 0xaa;

test "text that is given back is written over" {
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try scope.heapEngine();
    if (!engine.heap.general_pools) return error.SkipZigTest;
    engine.configureForTest(heap.Config.production);
    const allocator = heap.general.allocatorOf(engine);
    for ([_]usize{ 1, 24, 700, 5000, 200_000 }) |len| {
        const text = try allocator.alloc(u8, len);
        @memset(text, 'p');
        const was: []const u8 = text;
        allocator.free(text);
        try testing.expect(std.mem.allEqual(u8, was, fill));
    }
}

test "what a block of pointers has behind its first KiB is written over when it is given back" {
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try scope.heapEngine();
    if (!engine.heap.general_pools) return error.SkipZigTest;
    engine.configureForTest(heap.Config.production);
    const allocator = heap.general.allocatorOf(engine);
    var one: u32 = 1;
    for ([_]usize{ 1100, 5000 }) |bytes| {
        const block = try allocator.alloc(*u32, bytes / @sizeOf(*u32));
        @memset(block, &one);
        const was: []const u8 = std.mem.sliceAsBytes(block);
        allocator.free(block);
        // The first KiB is the heap's own to clear, and to check when it issues the block again.
        try testing.expect(std.mem.allEqual(u8, was[0..1024], 0));
        try testing.expect(std.mem.allEqual(u8, was[1024..], fill));
    }
}
