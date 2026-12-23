//! What a pass of the quarantine costs (lane parse2, GitHub #735, part D). Past
//! three quarters of its cap the heap lets old held blocks go at every quarter
//! of the cap freed (heap.Engine.pass), and a page that sets a list's HTML in a
//! loop, in one task, makes a pass or two for every set. (Every eighth of it
//! until GitHub #774's batch, [ruling parse2-50]: then 3 in 16 left, and the
//! words of slots a pass had thinned had four free places of 32, where they
//! have twelve now.)
//!
//! - P1: what a pass knows is in the slot maps: it writes no memory of its own;
//! - P2: a pass makes one round, at the least odds that are enough - for a task
//!   of small frees 1 in 8 the first time and 6 in 16 from then on - and not a
//!   second of what is left;
//! - P3: at 6 in 16 as at 1 in 8 each block leaves on its own draw;
//! - P4: a word of draws has each bit set with its odds, whatever its
//!   neighbours are;
//! - P5: a round that by chance took too little is followed by another: the cap
//!   is never passed.
//!
//! A block held since before the last pass is in another state of its slot than
//! one freed since. To everybody else it is held all the same:
//!
//! - P6: freed again it is a double free;
//! - P7: a free that is no block's, or another kind's, is named as before;
//! - P8: no claim takes it, and after its task every one is free again;
//! - P9: a write into it is caught when the block is issued again.
//!
//! What the quarantine promises of a block is pinned in
//! parse2_held_spans_test.zig (G2, G2b, G2c, G8, G11, G12).

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

/// A node's State, in a block of 112 bytes with the place of its Instance (heap.node_head_bytes).
const ElementInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [10]u64 = @splat(0),
};
const ElementState = struct { _embedded: ElementInternal };
const block_bytes = heap.node_head_bytes + @sizeOf(ElementState);

fn cappedScope(scope: *BrowserScope, cap: usize) !*heap.Engine {
    const engine = try scope.heapEngine();
    var config = heap.Config.production;
    config.quarantine_cap = cap;
    engine.configureForTest(config);
    return engine;
}

test "P1: a task that frees many times the cap commits no page for its quarantine" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try cappedScope(&scope, heap.Config.production_quarantine_cap);
    engine.beginTask();
    for (0..4 * heap.Config.production_quarantine_cap / block_bytes) |_| {
        scope.arena.destroy(ElementState, try scope.arena.create(ElementState));
    }
    const stats = engine.stats();
    try testing.expect(stats.quarantine_total_evicted > 0);
    // The spans of what is held fit in the list's own first entries.
    try testing.expectEqual(@as(usize, 0), stats.quarantine_external_bytes);
    engine.endTask();
}

/// The rounds of draws the heap's passes made, or, of a heap that does not
/// count them, none: every pass is then taken to have made one.
fn roundsOf(engine: *heap.Engine) usize {
    return if (comptime @hasField(@TypeOf(engine.quarantine), "total_rounds")) engine.quarantine.total_rounds else 0;
}

/// Free blocks one by one, a dozen caps of them, and look at every pass.
const Passes = struct {
    /// Passes that let blocks go, by the odds they are nearest.
    eighths: usize = 0,
    six_sixteenths: usize = 0,
    /// Passes one round was not enough for.
    more: usize = 0,
    /// Pairs of neighbours old at a pass of 6 in 16, and those both gone in it.
    pairs: usize = 0,
    both: usize = 0,

    fn run(self: *Passes, seed: u64) !void {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const cap = heap.Config.production_quarantine_cap;
        const interval = cap / 4;
        const engine = try cappedScope(&scope, cap);
        engine.prng = std.Random.DefaultPrng.init(seed);
        const blocks = try testing.allocator.alloc(*ElementState, 12 * cap / block_bytes);
        defer testing.allocator.free(blocks);
        const was_held = try testing.allocator.alloc(bool, blocks.len);
        defer testing.allocator.free(was_held);
        for (blocks) |*block| block.* = try scope.arena.create(ElementState);
        engine.beginTask();
        defer engine.endTask();
        var evicted: usize = 0;
        var rounds: usize = 0;
        // The blocks freed when the last pass ended, and what was held then.
        var old_end: usize = 0;
        var old: usize = 0;
        @memset(was_held, false);
        for (blocks, 1..) |block, freed| {
            scope.arena.destroy(ElementState, block);
            const stats = engine.stats();
            if (stats.quarantine_bytes > cap - interval and stats.quarantine_total_evicted == evicted) continue;
            const gone = stats.quarantine_total_evicted - evicted;
            if (gone != 0) {
                try testing.expect(stats.quarantine_bytes <= cap - interval);
                const made = roundsOf(engine) - rounds;
                rounds += made;
                self.more += @intFromBool(made > 1);
                evicted = stats.quarantine_total_evicted;
                // Of `old` blocks each on its own: within five standard
                // deviations of the one odds or the other.
                const n: f64 = @floatFromInt(old);
                const left: f64 = @floatFromInt(gone);
                const at_eighth = @abs(left - n / 8) < 5 * @sqrt(n * 7) / 8;
                const at_six = @abs(left - n * 6 / 16) < 5 * @sqrt(n * 60) / 16;
                if (made <= 1 and !at_eighth and !at_six) {
                    std.debug.print("a pass let {d} of {d} old blocks go\n", .{ gone, old });
                    return error.NotOneRound;
                }
                // The odds are over twenty deviations apart at 3,000 blocks.
                const six = left / n > 1.0 / 4.0;
                self.eighths += @intFromBool(!six);
                self.six_sixteenths += @intFromBool(six and made <= 1);
                if (six and made <= 1) {
                    for (1..old_end) |i| {
                        if (!was_held[i] or !was_held[i - 1]) continue;
                        self.pairs += 1;
                        self.both += @intFromBool(!engine.isQuarantined(blocks[i]) and !engine.isQuarantined(blocks[i - 1]));
                    }
                }
            } else if (old_end != 0 or stats.quarantine_bytes <= cap / 2) continue;
            // A pass ended here (the task's first lets nothing go).
            old_end = freed;
            old = stats.quarantine_blocks;
            for (blocks[0..freed], was_held[0..freed]) |b, *held| held.* = engine.isQuarantined(b);
        }
    }
};

test "P2, P3: a pass makes one round at the least odds that are enough, each old block on its own draw" {
    var passes: Passes = .{};
    for (0..4) |seed| try passes.run(0xface + seed);
    // The task's first that draws has little to let go; one round is enough for
    // every later one but a few.
    try testing.expectEqual(@as(usize, 4), passes.eighths);
    try testing.expect(passes.six_sixteenths >= 150);
    try testing.expect(passes.more * 10 < passes.six_sixteenths);
    // Two neighbours both gone at 6 in 16 each: 36 in 256 of the pairs; were
    // a block's leaving to take its neighbour with it, 96.
    try testing.expect(passes.pairs > 50_000);
    const both = passes.both * 2560 / passes.pairs;
    try testing.expect(both > 340 and both < 380);
}

test "P4: a word of draws has each bit set with its odds, whatever its neighbours are" {
    if (comptime !@hasDecl(heap, "PassDraws")) return error.NoPassDraws;
    const words = 20_000;
    for (1..17) |sixteenths| {
        errdefer std.debug.print("odds of {d} in 16\n", .{sixteenths});
        var draws: heap.PassDraws = .{ .prng = .init(0x1234_5678 + sixteenths) };
        var ones: [64]usize = @splat(0);
        var with_next: usize = 0;
        var before: u64 = 0;
        var again: usize = 0;
        for (0..words) |_| {
            const bits = draws.oneIn(@intCast(sixteenths));
            for (&ones, 0..) |*count, bit| count.* += @intCast(bits >> @intCast(bit) & 1);
            with_next += @popCount(bits & bits >> 1);
            again += @popCount(bits & before);
            before = bits;
        }
        const p = @as(f64, @floatFromInt(sixteenths)) / 16;
        // Five standard deviations for each bit, over 1,024 of them here.
        const n: f64 = words;
        for (ones) |count| try testing.expect(@abs(@as(f64, @floatFromInt(count)) - n * p) <= 5 * @sqrt(n * p * (1 - p)));
        // Two neighbours of a word, and a bit of two words running.
        const pairs: f64 = words * 63;
        try testing.expect(@abs(@as(f64, @floatFromInt(with_next)) - pairs * p * p) <= 5 * @sqrt(pairs * p * p * (1 - p * p) * 3) + 1);
        const runs: f64 = (words - 1) * 64;
        try testing.expect(@abs(@as(f64, @floatFromInt(again)) - runs * p * p) <= 5 * @sqrt(runs * p * p * (1 - p * p) * 3) + 1);
    }
}

test "P5: a round that by chance took too little is followed by another, and the cap is never passed" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    // So few blocks that a round is short of what it aims at now and then: 100
    // old ones at 6 in 16 are 37, standard deviation 5, where 28 must go.
    const cap = 16 * 1024;
    const engine = try cappedScope(&scope, cap);
    if (comptime !@hasField(@TypeOf(engine.quarantine), "total_rounds")) return error.RoundsNotCounted;
    engine.prng = std.Random.DefaultPrng.init(0x5eed);
    engine.beginTask();
    var passes: usize = 0;
    var again: usize = 0;
    var rounds: usize = 0;
    for (0..100 * cap / block_bytes) |_| {
        const block = try scope.arena.create(ElementState);
        scope.arena.destroy(ElementState, block);
        const held = engine.stats().quarantine_bytes;
        try testing.expect(held <= cap);
        try testing.expect(engine.isQuarantined(block));
        const made = engine.quarantine.total_rounds - rounds;
        if (made == 0) continue;
        // However many rounds it took, the next interval fits under the cap.
        try testing.expect(held <= cap - cap / 4);
        rounds += made;
        passes += 1;
        again += @intFromBool(made > 1);
    }
    engine.endTask();
    // Hundreds of passes; one round was enough for most, and this seed has
    // passes it was not enough for.
    try testing.expect(passes > 300);
    try testing.expect(again > 0 and again < passes / 2);
}

/// Whether the quarantine holds `ptr` since before its last pass; false of a
/// heap that does not say.
fn isHeldOld(engine: *heap.Engine, ptr: *const anyopaque) bool {
    return if (comptime @hasDecl(heap.Engine, "isHeldOld")) engine.isHeldOld(ptr) else false;
}

/// Three blocks and an Instance slot held since before the last pass, in a task
/// that goes on, beside one block of their span that is not freed.
const Old = struct {
    scope: *BrowserScope,
    engine: *heap.Engine,
    blocks: [3]*ElementState,
    slot: *runtime.Instance,
    live: *ElementState,
    filler: []*ElementState,

    const cap = 64 * 1024;
    const no_methods = .{};
    const vtable: runtime.VTable = .{ .name = "Parse2Pass", .deinit = null, .methods_ptr = &no_methods };

    fn begin(scope: *BrowserScope) !Old {
        const engine = try cappedScope(scope, cap);
        engine.checks = .report;
        if (comptime !@hasDecl(heap.Engine, "isHeldOld")) return error.NoOldState;
        const filler = try testing.allocator.alloc(*ElementState, cap / 2 / block_bytes + 1);
        errdefer testing.allocator.free(filler);
        var made: Old = .{ .scope = scope, .engine = engine, .blocks = undefined, .slot = undefined, .live = undefined, .filler = filler };
        for (&made.blocks) |*block| block.* = try scope.arena.create(ElementState);
        made.live = try scope.arena.create(ElementState);
        made.slot = try scope.slab.alloc(&vtable);
        for (filler) |*block| block.* = try scope.arena.create(ElementState);
        engine.beginTask();
        for (made.blocks) |block| scope.arena.destroy(ElementState, block);
        scope.slab.free(made.slot);
        try testing.expect(!isHeldOld(engine, made.blocks[0]) and !isHeldOld(engine, made.slot));
        // Past half the cap: the first pass, which draws nothing.
        for (filler) |block| scope.arena.destroy(ElementState, block);
        try testing.expectEqual(@as(usize, 0), engine.stats().quarantine_total_evicted);
        for (made.blocks) |block| try testing.expect(isHeldOld(engine, block) and engine.isQuarantined(block));
        try testing.expect(isHeldOld(engine, made.slot) and engine.isQuarantined(made.slot));
        return made;
    }

    fn end(old: *Old) !void {
        old.engine.endTask();
        for (old.blocks) |block| try testing.expect(!old.engine.isQuarantined(block));
        try testing.expect(!old.engine.isQuarantined(old.slot));
        old.scope.arena.destroy(ElementState, old.live);
        testing.allocator.free(old.filler);
        try testing.expectEqual(@as(?heap.Violation, null), old.engine.takeViolation());
    }
};

test "P6: a block held since before the last pass, freed again, is a double free" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var old = try Old.begin(&scope);
    const before = old.engine.stats();
    for (old.blocks) |block| {
        old.engine.free(@ptrCast(block), @sizeOf(ElementState), @alignOf(ElementState));
        try testing.expectEqual(@as(?heap.Violation, .double_free), old.engine.takeViolation());
    }
    old.engine.freeInstance(@ptrCast(old.slot));
    try testing.expectEqual(@as(?heap.Violation, .double_free), old.engine.takeViolation());
    // The pair, by the one path that frees both, and each with a live other.
    old.engine.freeInstanceWith(@ptrCast(old.slot), @ptrCast(old.blocks[0]), @sizeOf(ElementState), @alignOf(ElementState));
    try testing.expectEqual(@as(?heap.Violation, .double_free), old.engine.takeViolation());
    try testing.expectEqualDeep(before, old.engine.stats());
    for (old.blocks) |block| try testing.expect(isHeldOld(old.engine, block));
    try old.end();
}

test "P7: a free of what is no block, or of another kind's, is named beside old held blocks as beside others" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var old = try Old.begin(&scope);
    const before = old.engine.stats();
    for ([_]*ElementState{ old.blocks[1], old.live }) |block| {
        const bytes: [*]u8 = @ptrCast(block);
        old.engine.free(bytes + 16, @sizeOf(ElementState), @alignOf(ElementState));
        try testing.expectEqual(@as(?heap.Violation, .invalid_free), old.engine.takeViolation());
        old.engine.free(bytes, 2 * @sizeOf(ElementState), @alignOf(ElementState));
        try testing.expectEqual(@as(?heap.Violation, .wrong_size), old.engine.takeViolation());
        old.engine.freeInstance(@ptrCast(bytes));
        try testing.expectEqual(@as(?heap.Violation, .invalid_free), old.engine.takeViolation());
    }
    old.engine.free(@ptrCast(old.slot), 32, 8);
    try testing.expectEqual(@as(?heap.Violation, .invalid_free), old.engine.takeViolation());
    try testing.expectEqualDeep(before, old.engine.stats());
    try old.end();
}

test "P8: no claim takes a block held since before the last pass, and after its task every one is issued again once" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var old = try Old.begin(&scope);
    // Every claim anew: the lowest free slots, among them those around the
    // held ones.
    old.engine.returnClaims();
    var made: [512]*ElementState = undefined;
    for (&made) |*block| {
        block.* = try scope.arena.create(ElementState);
        for (old.blocks) |held| try testing.expect(block.* != held and !old.engine.isClaimed(held));
        try testing.expect(std.mem.findScalar(*ElementState, old.filler, block.*) == null);
    }
    var slots: [64]*runtime.Instance = undefined;
    for (&slots) |*slot| {
        slot.* = try scope.slab.alloc(&Old.vtable);
        try testing.expect(slot.* != old.slot and !old.engine.isClaimed(old.slot));
    }
    const count = old.filler.len + old.blocks.len;
    const waited = try testing.allocator.dupe(*ElementState, old.filler);
    defer testing.allocator.free(waited);
    try old.end();
    old.engine.returnClaims();
    var seen: [3]usize = @splat(0);
    var others: usize = 0;
    const again = try testing.allocator.alloc(*ElementState, count);
    defer testing.allocator.free(again);
    for (again) |*block| {
        block.* = try scope.arena.create(ElementState);
        for (old.blocks, &seen) |held, *n| n.* += @intFromBool(block.* == held);
        others += @intFromBool(std.mem.findScalar(*ElementState, waited, block.*) != null);
    }
    try testing.expectEqual([3]usize{ 1, 1, 1 }, seen);
    // The live block's slot is free too by now, and may have been issued.
    try testing.expect(others >= waited.len - 1);
    for (again) |block| scope.arena.destroy(ElementState, block);
    for (made) |block| scope.arena.destroy(ElementState, block);
    for (slots) |slot| scope.slab.free(slot);
    try testing.expectEqual(@as(?heap.Violation, null), old.engine.takeViolation());
}

test "P9: a write into a block held since before the last pass is caught when the block is issued again" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var old = try Old.begin(&scope);
    for (old.blocks) |block| for (block._embedded.words) |word| try testing.expectEqual(@as(u64, 0), word);
    old.blocks[1]._embedded.words[3] = 0xbad;
    try old.end();
    old.engine.returnClaims();
    var caught: usize = 0;
    const again = try testing.allocator.alloc(*ElementState, old.blocks.len + 64);
    defer testing.allocator.free(again);
    for (again) |*block| {
        block.* = try scope.arena.create(ElementState);
        if (old.engine.takeViolation()) |violation| {
            try testing.expectEqual(heap.Violation.write_after_free, violation);
            try testing.expectEqual(old.blocks[1], block.*);
            caught += 1;
        }
        // Issued zeroed all the same.
        for (block.*._embedded.words) |word| try testing.expectEqual(@as(u64, 0), word);
    }
    try testing.expectEqual(@as(usize, 1), caught);
    for (again) |block| scope.arena.destroy(ElementState, block);
}
