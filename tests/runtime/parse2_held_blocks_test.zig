//! General blocks in the quarantine (lane parse2, GitHub #735). A State block,
//! an Instance slot or a satellite is held in its span, and old ones leave a
//! pass at a time (parse2_pass_test.zig). A general block has an entry of its
//! own, and comes back through the window agent's cache, a stack of 8 to 64
//! blocks a class. A pass that let an eighth of a style recalculation's small
//! blocks go at once filled those stacks, gave the rest back to their spans
//! under the lock, and had them fetched again one refill at a time: 4 to 9 %
//! of the selector, style and event rows.
//!
//! - B1: a task that frees general blocks past the cap gives back one for each
//!   it frees, and its cache neither spills nor refills;
//! - B2: whatever the sizes and whatever else is freed, a block is issued to
//!   nobody until an eighth of the cap has been freed after it (a node's until a
//!   quarter: parse2_held_spans_test.zig, G11);
//! - B3: and the cap is never passed (a block of over three quarters of it is not
//!   held, seven eighths until [ruling parse2-50]: what a pass leaves, so that
//!   the frees up to the next one fit);
//! - B4: general blocks and nodes' blocks freed by turns are held alike;
//! - B5: which block leaves is a draw: among those held long enough, each may
//!   stay or go, and its neighbour's leaving says nothing about it;
//! - B5b: and blocks come back in no order of their frees ([ruling parse2-38]);
//! - B6: the spans with held blocks are a list of their own, which may spill
//!   while the general blocks' does too, and both are empty after the task;
//! - B7: an agent that ends in the middle of its task leaves both held;
//! - B8, B9: a block of most of the cap that leaves as its turn comes takes its
//!   room with it: the nodes' blocks freed after it make the next pass no later,
//!   and a pass always finds enough that is old.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

/// A node's State, and the bytes of its block: 112, with the place of its Instance (heap.node_head_bytes).
const ElementInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [10]u64 = @splat(0),
};
const ElementState = struct { _embedded: ElementInternal };
const state_bytes = heap.node_head_bytes + @sizeOf(ElementState);

const cap = heap.Config.production_quarantine_cap;
const interval = cap / 8;

/// A production heap with `quarantine_cap` and its window agent's cache.
const Heap = struct {
    scope: *BrowserScope,
    engine: *heap.Engine,
    cache: *heap.AgentCache,
    memory: std.mem.Allocator,

    fn start(scope: *BrowserScope, quarantine_cap: usize) !Heap {
        const engine = try scope.heapEngine();
        if (!engine.heap.general_pools) return error.SkipZigTest;
        var config = heap.Config.production;
        config.quarantine_cap = quarantine_cap;
        engine.configureForTest(config);
        const cache = try engine.attachAgent();
        return .{ .scope = scope, .engine = engine, .cache = cache, .memory = cache.allocator() };
    }
};

/// The rounds of draws the heap's passes made.
fn roundsOf(engine: *heap.Engine) usize {
    return engine.quarantine.total_rounds;
}

/// The entries of the quarantine's list of spans.
fn spansListed(engine: *heap.Engine) !usize {
    if (comptime !@hasField(@TypeOf(engine.quarantine), "spans")) return error.NoListOfSpans;
    return engine.quarantine.spans;
}

test "B1: a task that frees general blocks past the cap gives back one for one, from its cache's stack" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const h = try Heap.start(&scope, cap);
    defer h.engine.detachAgent(h.cache);
    h.engine.beginTask();
    const size = 64;
    for (0..2 * cap / size) |_| h.memory.free(try h.memory.alloc(u64, size / 8));
    const warm = h.engine.stats();
    try testing.expect(warm.quarantine_total_evicted > 0);
    const freed = 20 * cap / size;
    for (0..freed) |_| h.memory.free(try h.memory.alloc(u64, size / 8));
    const after = h.engine.stats();
    // What the cache issued came off its stack, and what it was given back
    // stayed on it: no block came out of a span or went back into one.
    try testing.expectEqual(warm.general_objects.total_allocations, after.general_objects.total_allocations);
    try testing.expectEqual(freed, after.quarantine_total_evicted - warm.quarantine_total_evicted);
    try testing.expectEqual(warm.quarantine_bytes, after.quarantine_bytes);
    try testing.expectEqual(@as(usize, 0), roundsOf(h.engine));
    h.engine.endTask();
}

/// Blocks of many sizes and the nodes' State blocks, each freed as soon as it
/// is made, and what was freed in the last eighth of the cap.
const Recent = struct {
    const Freed = struct { address: usize, at: usize };

    h: Heap,
    random: std.Random,
    quarantine_cap: usize,
    ring: std.array_list.Managed(Freed),
    first: usize = 0,
    addresses: std.AutoHashMap(usize, void),
    freed: usize = 0,
    /// States among 256 frees.
    states: usize,

    fn init(h: Heap, random: std.Random, quarantine_cap: usize, states: usize) Recent {
        return .{
            .h = h,
            .random = random,
            .quarantine_cap = quarantine_cap,
            .ring = .init(testing.allocator),
            .addresses = .init(testing.allocator),
            .states = states,
        };
    }

    fn deinit(self: *Recent) void {
        self.ring.deinit();
        self.addresses.deinit();
    }

    fn sizeOfNext(self: *Recent) usize {
        const draw = self.random.uintLessThan(usize, 1000);
        const words = if (draw < 900)
            // A small class of the cache.
            1 + self.random.uintLessThan(usize, 64)
        else if (draw < 985)
            64 + self.random.uintLessThan(usize, 192)
        else if (draw < 998)
            // Past the cache's classes: a span's own, then a run's.
            256 + self.random.uintLessThan(usize, 4096)
        else
            // From an eighth of the cap to a little more than all of it.
            self.quarantine_cap / 64 + self.random.uintLessThan(usize, self.quarantine_cap / 8);
        return words * 8;
    }

    fn step(self: *Recent) !void {
        const engine = self.h.engine;
        const before = engine.quarantine.total_held;
        var address: usize = undefined;
        var bytes: usize = state_bytes;
        // A block the allocator hands out was not freed lately.
        if (self.random.uintLessThan(usize, 256) < self.states) {
            const block = try self.h.scope.arena.create(ElementState);
            address = @intFromPtr(block);
            try testing.expect(!self.addresses.contains(address));
            self.h.scope.arena.destroy(ElementState, block);
        } else {
            const size = self.sizeOfNext();
            bytes = blockBytes(size);
            const block = try self.h.memory.alloc(u64, size / 8);
            address = @intFromPtr(block.ptr);
            try testing.expect(!self.addresses.contains(address));
            self.h.memory.free(block);
        }
        try testing.expect(engine.quarantine.held_bytes <= self.quarantine_cap);
        // Larger than three quarters of the cap: not held.
        const held = bytes <= self.quarantine_cap - self.quarantine_cap / 4;
        try testing.expectEqual(before + @intFromBool(held), engine.quarantine.total_held);
        if (!held) return;
        self.freed += bytes;
        // One freed an eighth of the cap ago may have left; none since has.
        while (self.first < self.ring.items.len) : (self.first += 1) {
            const oldest = self.ring.items[self.first];
            if (self.freed - oldest.at < self.quarantine_cap / 8) {
                try testing.expect(engine.isQuarantined(@ptrFromInt(oldest.address)));
                break;
            }
            _ = self.addresses.remove(oldest.address);
        }
        try testing.expect(engine.isQuarantined(@ptrFromInt(address)));
        try self.ring.append(.{ .address = address, .at = self.freed });
        try self.addresses.put(address, {});
    }
};

/// What a general block of `size` bytes takes: its class, or whole spans.
fn blockBytes(size: usize) usize {
    if (size <= heap.GeneralClasses.max_size) return heap.GeneralClasses.bytes(heap.GeneralClasses.of(size));
    return std.mem.alignForward(usize, size, heap.span_bytes);
}

test "B2, B3: a freed block of any size is issued to nobody until an eighth of the cap was freed after it, and the cap is never passed" {
    for ([_]usize{ cap, 256 * 1024 }) |quarantine_cap| {
        for ([_]usize{ 0, 16, 128, 240 }, 0..) |states, seed| {
            errdefer std.debug.print("cap {d}, {d} states in 256\n", .{ quarantine_cap, states });
            var scope = BrowserScope.init(testing.allocator);
            defer scope.deinit();
            const h = try Heap.start(&scope, quarantine_cap);
            defer h.engine.detachAgent(h.cache);
            var prng = std.Random.DefaultPrng.init(0xb2 + seed);
            var recent = Recent.init(h, prng.random(), quarantine_cap, states);
            defer recent.deinit();
            h.engine.beginTask();
            for (0..30_000) |_| try recent.step();
            h.engine.endTask();
            try testing.expectEqual(@as(usize, 0), h.engine.stats().quarantine_blocks);
        }
    }
}

test "B4: general blocks and nodes' blocks freed by turns are held alike" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const h = try Heap.start(&scope, cap);
    defer h.engine.detachAgent(h.cache);
    h.engine.beginTask();
    var states: usize = 0;
    var blocks: usize = 0;
    var looks: usize = 0;
    for (0..40 * cap / (2 * state_bytes)) |i| {
        scope.arena.destroy(ElementState, try scope.arena.create(ElementState));
        h.memory.free(try h.memory.alloc(u64, state_bytes / 8));
        if (i < 4 * cap / (2 * state_bytes) or i % 500 != 0) continue;
        const stats = h.engine.stats();
        states += stats.node.quarantined_blocks;
        blocks += stats.objects.quarantined_blocks;
        looks += 1;
    }
    // Within a quarter of each other, on average over 36 caps of frees.
    try testing.expect(looks > 100);
    errdefer std.debug.print("in {d} looks {d} general blocks and {d} of nodes\n", .{ looks, blocks, states });
    try testing.expect(blocks * 4 < states * 5 and states * 4 < blocks * 5);
    h.engine.endTask();
}

test "B5: which general block leaves is a draw of its own" {
    var gone: [12]usize = @splat(0);
    var both: [12]usize = @splat(0);
    const size = 64;
    const of_interval = interval / size;
    const runs = 8;
    for (0..runs) |seed| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const h = try Heap.start(&scope, cap);
        defer h.engine.detachAgent(h.cache);
        h.engine.prng = std.Random.DefaultPrng.init(0xb5 + seed);
        const blocks = try testing.allocator.alloc([]u64, 24 * of_interval);
        defer testing.allocator.free(blocks);
        for (blocks) |*block| block.* = try h.memory.alloc(u64, size / 8);
        h.engine.beginTask();
        // Nothing is issued meanwhile: a block no longer held has left.
        for (blocks) |block| h.memory.free(block);
        // By age, an eighth of the cap at a time, the youngest first.
        for (&gone, &both, 0..) |*g, *b, age| {
            const of_age = blocks[blocks.len - (age + 1) * of_interval ..][0..of_interval];
            var before = false;
            for (of_age) |block| {
                const left = !h.engine.isQuarantined(block.ptr);
                g.* += @intFromBool(left);
                b.* += @intFromBool(left and before);
                before = left;
            }
        }
        h.engine.endTask();
    }
    const all: f64 = @floatFromInt(runs * of_interval);
    try testing.expectEqual(@as(usize, 0), gone[0]);
    // Past two of the minimum's lengths every block is old, and one leaves of
    // about six old ones an eighth of the cap: a draw each, so many stay, many
    // go, and the older the more. Two neighbours go together no more often than
    // two that are not.
    for (3..12) |age| {
        errdefer std.debug.print("age {d}: {d} of {d} gone, {d} with the one before\n", .{ age, gone[age], runs * of_interval, both[age] });
        const p = @as(f64, @floatFromInt(gone[age])) / all;
        try testing.expect(p > 0.15 and p < 0.92);
        try testing.expect(gone[age] > gone[age - 1]);
        const pairs = @as(f64, @floatFromInt(both[age])) / all;
        try testing.expect(@abs(pairs - p * p) < 0.03);
    }
}

test "B5b: general blocks come back in no order of their frees" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const h = try Heap.start(&scope, cap);
    defer h.engine.detachAgent(h.cache);
    h.engine.prng = std.Random.DefaultPrng.init(0xb5b);
    // Which free each address was last in.
    var freed_at: std.AutoHashMap(usize, usize) = .init(testing.allocator);
    defer freed_at.deinit();
    const size = 64;
    h.engine.beginTask();
    var before: ?usize = null;
    var later: usize = 0;
    var near: usize = 0;
    var pairs: usize = 0;
    for (0..6 * cap / size) |i| {
        const block = try h.memory.alloc(u64, size / 8);
        const again = freed_at.get(@intFromPtr(block.ptr));
        if (again) |at| if (before) |last| {
            pairs += 1;
            later += @intFromBool(at > last);
            near += @intFromBool(@max(at, last) - @min(at, last) <= 8);
        };
        before = again;
        h.memory.free(block);
        try freed_at.put(@intFromPtr(block.ptr), i);
    }
    h.engine.endTask();
    // Five caps of them. Of two in a row the second was freed later than the
    // first as often as earlier, and hardly ever just before or after it: they
    // are two of thousands.
    try testing.expect(pairs > 30_000);
    try testing.expect(later * 20 > pairs * 9 and later * 20 < pairs * 11);
    try testing.expect(near * 50 < pairs);
}

test "B6: the spans with held blocks and the general blocks are lists apart, and may spill together" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const h = try Heap.start(&scope, cap);
    defer h.engine.detachAgent(h.cache);
    // One block freed of each of 600 spans of nodes' blocks.
    const of_span = heap.span_bytes / state_bytes;
    const states = try testing.allocator.alloc(*ElementState, 600 * of_span);
    defer testing.allocator.free(states);
    for (states) |*state| state.* = try scope.arena.create(ElementState);
    for (0..3) |round| {
        h.engine.beginTask();
        try testing.expectEqual(@as(usize, 0), try spansListed(h.engine));
        var i: usize = round;
        while (i < states.len) : (i += of_span) scope.arena.destroy(ElementState, states[i]);
        const spans = try spansListed(h.engine);
        try testing.expect(spans >= 550);
        try testing.expectEqual(@as(usize, 0), h.engine.quarantine.count);
        // 1,000 general blocks take no span's place.
        for (0..1000) |_| h.memory.free(try h.memory.alloc(u64, 4));
        try testing.expectEqual(spans, try spansListed(h.engine));
        try testing.expectEqual(@as(usize, 1000), h.engine.quarantine.count);
        const stats = h.engine.stats();
        try testing.expectEqual(states.len / of_span + 1000, stats.quarantine_blocks);
        try testing.expectEqual(states.len / of_span * state_bytes + 32 * 1000, stats.quarantine_bytes);
        try testing.expect(stats.quarantine_external_bytes > 0);
        i = round;
        while (i < states.len) : (i += of_span) try testing.expect(h.engine.isQuarantined(states[i]));
        h.engine.endTask();
        try testing.expectEqual(@as(usize, 0), h.engine.stats().quarantine_blocks);
        i = round;
        while (i < states.len) : (i += of_span) try testing.expect(!h.engine.isQuarantined(states[i]));
        // Made again for the next round, in whatever places.
        i = round;
        while (i < states.len) : (i += of_span) states[i] = try scope.arena.create(ElementState);
    }
    for (states) |state| scope.arena.destroy(ElementState, state);
}

test "B7: an agent that ends in the middle of its task leaves its general blocks held beside the nodes'" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const h = try Heap.start(&scope, cap);
    var blocks: [40][]u64 = undefined;
    var states: [40]*ElementState = undefined;
    for (&blocks, &states) |*block, *state| {
        block.* = try h.memory.alloc(u64, 16);
        state.* = try scope.arena.create(ElementState);
    }
    h.engine.beginTask();
    for (blocks, states) |block, state| {
        h.memory.free(block);
        scope.arena.destroy(ElementState, state);
    }
    try testing.expectEqual(@as(usize, 40), h.cache.heldBlocks(0) - stacked(h.cache));
    h.engine.detachAgent(h.cache);
    for (blocks, states) |block, state| {
        try testing.expect(h.engine.isQuarantined(block.ptr));
        try testing.expect(h.engine.isQuarantined(state));
    }
    const held = h.engine.stats();
    try testing.expectEqual(@as(usize, 80), held.quarantine_blocks);
    try testing.expectEqual(@as(usize, 0), held.general_objects.live_blocks);
    h.engine.endTask();
    for (blocks, states) |block, state| {
        try testing.expect(!h.engine.isQuarantined(block.ptr));
        try testing.expect(!h.engine.isQuarantined(state));
    }
    try testing.expectEqual(@as(usize, 0), h.engine.stats().quarantine_blocks);
}

fn stacked(cache: *heap.AgentCache) usize {
    var n: usize = 0;
    for (cache.counts[0]) |count| n += count;
    return n;
}

/// Nodes' blocks alone, `bytes` of them, each freed as soon as it is made.
fn freeNodes(h: Heap, bytes: usize) !void {
    for (0..bytes / state_bytes) |_| {
        const block = try h.scope.arena.create(ElementState);
        h.scope.arena.destroy(ElementState, block);
        try testing.expect(h.engine.quarantine.held_bytes <= cap);
        try testing.expect(h.engine.isQuarantined(block));
    }
}

/// A general block of `bytes`, freed as soon as it is made. Its address.
fn freeBlock(h: Heap, bytes: usize) !*const anyopaque {
    const block = try h.memory.alloc(u64, bytes / 8);
    h.memory.free(block);
    try testing.expect(h.engine.quarantine.held_bytes <= cap);
    return block.ptr;
}

test "B8: a block of most of the cap leaves in its turn, and the nodes' blocks freed after it make the next pass in time" {
    // Eighths of the cap the block takes, and sixty-fourths of nodes' blocks
    // freed before a small general block makes it leave.
    for (4..8) |eighths| for ([_]usize{ 0, 3, 7 }) |nodes| {
        errdefer std.log.err("a block of {d}/8 of the cap, {d}/64 of nodes' blocks", .{ eighths, nodes });
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const h = try Heap.start(&scope, cap);
        defer h.engine.detachAgent(h.cache);
        h.engine.beginTask();
        try freeNodes(h, 2 * cap);
        const large = try freeBlock(h, eighths * cap / 8);
        try freeNodes(h, nodes * cap / 64);
        for (0..cap / 64) |_| {
            if (!h.engine.isQuarantined(large)) break;
            _ = try freeBlock(h, 64);
        }
        try testing.expect(!h.engine.isQuarantined(large));
        // The room it left is no room for blocks that are not old.
        try freeNodes(h, 4 * cap);
        h.engine.endTask();
        try testing.expectEqual(@as(usize, 0), h.engine.stats().quarantine_blocks);
    };
}

test "B9: large blocks, small ones and nodes' blocks alone or by turns, for any while: a pass always finds enough that is old" {
    for (0..4) |seed| {
        errdefer std.log.err("seed {d}", .{seed});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const h = try Heap.start(&scope, cap);
        defer h.engine.detachAgent(h.cache);
        var prng = std.Random.DefaultPrng.init(0xb9 + seed);
        const random = prng.random();
        h.engine.beginTask();
        for (0..20) |_| {
            if (random.boolean()) _ = try freeBlock(h, heap.span_bytes * (4 + random.uintLessThan(usize, 29)));
            try freeNodes(h, random.uintLessThan(usize, cap / 8));
            const size = @as(usize, 8) << random.uintLessThan(u6, 9);
            for (0..random.uintLessThan(usize, @min(1500, cap / 6 / size))) |_| _ = try freeBlock(h, size);
            try freeNodes(h, random.uintLessThan(usize, 3 * cap / 2));
            const states = random.uintLessThan(usize, 257);
            for (0..random.uintLessThan(usize, 1000)) |_| {
                if (random.uintLessThan(usize, 256) < states) try freeNodes(h, state_bytes) else _ = try freeBlock(h, 8 * (1 + random.uintLessThan(usize, 64)));
            }
        }
        h.engine.endTask();
        try testing.expectEqual(@as(usize, 0), h.engine.stats().quarantine_blocks);
    }
}
