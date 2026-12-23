//! parse2 (GitHub #651): an agent's cache of general blocks is filled from a span, and gives blocks back to it, a WORD of
//! the span's slot map at a time, and the span's counts and tiers change once for all of them.
//!
//! Slot by slot, a refill cost 160 instructions a block and a spill 100, more than the allocation and the free they were
//! for: a Text of ten characters is one such block (one insertAdjacentHTML of one paragraph makes and frees one).
//!
//! The counts are the slot map words changed with the partition's lock held (`Engine.cache_map_writes`), no times.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

/// Red before: each slot is a write of its own.
const by_words = @hasField(heap.Engine, "cache_map_writes");

fn writesOf(engine: *const heap.Engine) usize {
    return if (by_words) engine.cache_map_writes else 0;
}

const Agent = struct {
    engine: *heap.Engine,
    cache: *heap.AgentCache,

    fn of(scope: *BrowserScope) !Agent {
        const engine = try scope.heapEngine();
        if (!engine.heap.general_pools) return error.SkipZigTest;
        return .{ .engine = engine, .cache = try engine.attachAgent() };
    }

    /// Every block is back in its span.
    fn end(self: Agent) !void {
        self.engine.detachAgent(self.cache);
        const Count = struct {
            fn line(lines: *usize, _: heap.LeakLine) void {
                lines.* += 1;
            }
        };
        var lines: usize = 0;
        _ = self.engine.leakReport(&lines, Count.line);
        try testing.expectEqual(@as(usize, 0), lines);
    }
};

test "an agent's cache takes sixteen blocks of a new span with one write of its slot map, and gives thirty-two back with two at most" {
    if (!by_words) return error.EachSlotByItself;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const agent: Agent = try .of(&scope);
    const allocator = agent.cache.allocator();
    const class = heap.GeneralClasses.of(16);
    const limit = heap.cacheLimit(class);
    const refill = limit / 4;

    var blocks: [320][]u8 = undefined;
    const before = writesOf(agent.engine);
    for (&blocks, 0..) |*block, i| {
        block.* = try allocator.alloc(u8, 16);
        @memset(block.*, @truncate(i));
    }
    // A refill is a quarter of the limit, and a word of the map is 32 slots.
    try testing.expectEqual(@as(usize, 0), 32 % refill);
    try testing.expectEqual(blocks.len / refill, writesOf(agent.engine) - before);

    const filled = writesOf(agent.engine);
    for (blocks, 0..) |block, i| {
        for (block) |byte| try testing.expectEqual(@as(u8, @truncate(i)), byte);
        allocator.free(block);
    }
    const spills = (blocks.len - limit) / (limit / 2);
    try testing.expect(writesOf(agent.engine) - filled <= spills * (limit / 2 / 32 + 1));
    try agent.end();
}

test "blocks given back out of order, of several spans, leave every span's counts even" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const agent: Agent = try .of(&scope);
    const allocator = agent.cache.allocator();
    const at_first = agent.engine.stats();

    var draw: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = draw.random();
    const Block = struct { bytes: []u8, words: bool, mark: u8 };
    var live: std.ArrayListUnmanaged(Block) = .empty;
    defer live.deinit(testing.allocator);
    var bytes_live: usize = 0;
    var words_live: usize = 0;
    const below = std.Random.uintLessThan;
    for (0..30_000) |_| {
        const grow = live.items.len < 40 or (live.items.len < 3_000 and random.uintLessThan(u8, 100) < 52);
        if (grow) {
            // Small classes most of the time: many to a word, and refills of several spans.
            const len = if (below(random, u8, 8) != 0) 1 + below(random, usize, 64) else 1 + below(random, usize, 2_048);
            const mark = random.int(u8);
            const words = random.boolean();
            const bytes: []u8 = if (words) std.mem.sliceAsBytes(try allocator.alloc(u64, (len + 7) / 8)) else try allocator.alloc(u8, len);
            @memset(bytes, mark);
            try live.append(testing.allocator, .{ .bytes = bytes, .words = words, .mark = mark });
            if (words) words_live += 1 else bytes_live += 1;
        } else {
            const block = live.swapRemove(below(random, usize, live.items.len));
            // Nobody else was given a byte of it.
            for (block.bytes) |byte| try testing.expectEqual(block.mark, byte);
            if (block.words) allocator.free(@as([]u64, @alignCast(std.mem.bytesAsSlice(u64, block.bytes)))) else allocator.free(block.bytes);
            if (block.words) words_live -= 1 else bytes_live -= 1;
        }
    }
    const now = agent.engine.stats();
    try testing.expectEqual(bytes_live, now.bytes.live_blocks - at_first.bytes.live_blocks);
    try testing.expectEqual(words_live, now.general_objects.live_blocks - at_first.general_objects.live_blocks);
    while (live.pop()) |block| {
        for (block.bytes) |byte| try testing.expectEqual(block.mark, byte);
        if (block.words) allocator.free(@as([]u64, @alignCast(std.mem.bytesAsSlice(u64, block.bytes)))) else allocator.free(block.bytes);
    }
    try agent.end();
}
