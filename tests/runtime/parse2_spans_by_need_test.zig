//! When an emptied span goes back to the OS (lane parse2, GitHub #774, [ruling
//! parse2-50]): the spans of nodes, of their side blocks and of general objects
//! wait by need. A page that drops a tree and builds the next one passed the cap
//! on what waits each time: it gave 1.7 MiB back inside its frees and took it
//! again inside its allocations, 5% of DOMParser's cycles. The ring's comment in
//! src/runtime/heap/root.zig says the rules; each has a test here:
//!
//! - N1: past the budget no span goes back inside a free;
//! - N2: what nothing needed from one look to the next, half a second, goes back
//!   at the ends of the tasks that follow, the oldest first, 64 spans a turn;
//!   what was needed again waits on;
//! - N3: a loop that builds and drops the same blocks for seconds gives none
//!   back and commits none;
//! - N4: a span committed while more than the budget waits is paid for with the
//!   one that has waited longest, so what is committed does not grow;
//! - N5: never more than 16 MiB waits, runs of several spans included.
//!
//! The bytes partition keeps its cap (hardfix3_heap_cost_test.zig, C3 and C7),
//! and an idle turn its 200 ms (A8, C4).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

const KiB: usize = 1024;
const MiB: usize = 1024 * KiB;

const block_bytes: usize = 1024;
const per_span: usize = heap.span_bytes / block_bytes;

/// A block of a partition whose spans wait by need: a node's, a block beside a
/// node, a general object. (A node's by its State, whose place in the block is
/// after the Instance's: heap.node_head_bytes.)
const Kind = enum {
    node,
    satellite,
    objects,

    fn alloc(kind: Kind, engine: *heap.Engine, size: usize) ![*]u8 {
        return switch (kind) {
            .node => engine.alloc(.{ .node = .element }, size - heap.node_head_bytes, 8, null, @returnAddress()),
            .satellite => engine.allocSatellite(size, 8, @returnAddress()),
            .objects => engine.allocGeneral(.objects, size, 8, @returnAddress()),
        };
    }

    fn free(kind: Kind, engine: *heap.Engine, block: [*]u8, size: usize) void {
        switch (kind) {
            .node => engine.free(block, size - heap.node_head_bytes, 8),
            .satellite => engine.freeSatellite(block, size, 8),
            .objects => engine.freeGeneral(block, size, 8),
        }
    }

    fn partition(kind: Kind) heap.PartitionId {
        return switch (kind) {
            .node => .node,
            .satellite => .satellite,
            .objects => .objects,
        };
    }

    fn stats(kind: Kind, engine: *heap.Engine) heap.PartitionStats {
        const all = engine.stats();
        return switch (kind) {
            .node => all.node,
            .satellite => all.satellite,
            .objects => all.objects,
        };
    }

    fn waiting(kind: Kind, engine: *heap.Engine) usize {
        return engine.emptySpanDirtyBytes(kind.partition());
    }
};

const kinds = [_]Kind{ .node, .satellite, .objects };

/// A heap as production has it, with room for every partition.
fn productionEngine(scope: *BrowserScope) !*heap.Engine {
    const engine = try scope.heapEngine();
    if (!engine.heap.general_pools or BrowserScope.Heap.profile == .pointer32) return error.SkipZigTest;
    engine.configureForTest(heap.Config.production);
    return engine;
}

/// One task of the window agent's loop at `now_ms`, in which nothing happens.
fn turn(engine: *heap.Engine, now_ms: u32) void {
    engine.setNow(now_ms);
    engine.beginTask();
    engine.endTask();
}

/// `spans` spans' worth of blocks of a kind.
const Blocks = struct {
    engine: *heap.Engine,
    kind: Kind,
    size: usize,
    all: [][*]u8,

    fn init(engine: *heap.Engine, kind: Kind, size: usize, spans: usize) !Blocks {
        return .{ .engine = engine, .kind = kind, .size = size, .all = try testing.allocator.alloc([*]u8, spans * (heap.span_bytes / size)) };
    }

    fn deinit(self: *Blocks) void {
        testing.allocator.free(self.all);
    }

    fn make(self: *Blocks) !void {
        for (self.all) |*block| block.* = try self.kind.alloc(self.engine, self.size);
    }

    fn free(self: *Blocks) void {
        for (self.all) |block| self.kind.free(self.engine, block, self.size);
    }

    fn state(self: *Blocks, block: usize) ?heap.SpanState {
        return self.engine.spanStateOf(self.all[block]);
    }
};

test "N1: a burst of frees past the budget gives no span back inside them" {
    for (kinds) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionEngine(&scope);
        engine.setNow(1_000);
        const spans = 4 * MiB / heap.span_bytes;
        var blocks = try Blocks.init(engine, kind, block_bytes, spans);
        defer blocks.deinit();
        try blocks.make();
        try testing.expect(engine.emptySpanBudget(kind.partition()) <= MiB);
        const before = kind.stats(engine);
        blocks.free();
        const after = kind.stats(engine);
        try testing.expectEqual(before.spans_decommitted, after.spans_decommitted);
        try testing.expectEqual(before.committed_span_bytes, after.committed_span_bytes);
        // All of it waits, but the span its class allocates from next.
        try testing.expect(kind.waiting(engine) >= (spans - 2) * heap.span_bytes);
    }
}

test "N2: what nothing needed from one look to the next goes back at the ends of tasks, the oldest first, 64 spans a turn; what was needed again waits on" {
    for (kinds) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionEngine(&scope);
        // A look: nothing waits.
        turn(engine, 1_000);
        const spans = 200;
        var blocks = try Blocks.init(engine, kind, block_bytes, spans);
        defer blocks.deinit();
        try blocks.make();
        blocks.free();
        // The next one sees what came since, and lets it wait.
        turn(engine, 1_500);
        const all = kind.waiting(engine);
        try testing.expect(all >= (spans - 2) * heap.span_bytes);
        // Meanwhile fifty of them are needed: the lowest, freed first.
        const again = blocks.all[0 .. 50 * per_span];
        for (again) |*block| block.* = try kind.alloc(engine, block_bytes);
        const needed = all - kind.waiting(engine);
        try testing.expect(needed >= 49 * heap.span_bytes and needed <= 51 * heap.span_bytes);
        for (again) |block| kind.free(engine, block, block_bytes);
        // Under half a second after the look: nothing goes.
        turn(engine, 1_999);
        const full = kind.waiting(engine);
        try testing.expect(full >= all - heap.span_bytes);
        const committed = kind.stats(engine).committed_span_bytes;

        const share = 64 * heap.span_bytes;
        turn(engine, 2_000);
        try testing.expectEqual(full - share, kind.waiting(engine));
        try testing.expectEqual(committed - share, kind.stats(engine).committed_span_bytes);
        // The oldest: the first ones not needed again.
        try testing.expectEqual(@as(?heap.SpanState, .decommitted), blocks.state(52 * per_span));
        try testing.expectEqual(@as(?heap.SpanState, .active), blocks.state(150 * per_span));
        turn(engine, 2_001);
        try testing.expectEqual(full - 2 * share, kind.waiting(engine));
        turn(engine, 2_002);
        turn(engine, 2_003);
        // What was needed again is all that waits.
        const left = kind.waiting(engine);
        try testing.expect(left >= needed - heap.span_bytes and left <= needed + heap.span_bytes);
        try testing.expectEqual(@as(?heap.SpanState, .active), blocks.state(10 * per_span));
        turn(engine, 2_499);
        try testing.expectEqual(left, kind.waiting(engine));
        // Until nothing needed it either.
        turn(engine, 2_500);
        try testing.expectEqual(@as(usize, 0), kind.waiting(engine));
        try testing.expect(kind.stats(engine).committed_span_bytes <= committed - full);
    }
}

test "N3: a loop that builds and drops the same blocks for ten seconds gives no span back and commits none" {
    for (kinds) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionEngine(&scope);
        var blocks = try Blocks.init(engine, kind, block_bytes, 150);
        defer blocks.deinit();
        var start: heap.PartitionStats = undefined;
        for (0..100) |i| {
            engine.setNow(1_000 + 100 * @as(u32, @intCast(i)));
            engine.beginTask();
            try blocks.make();
            blocks.free();
            engine.endTask();
            const now = kind.stats(engine);
            if (i == 1) start = now;
            if (i <= 1) continue;
            try testing.expectEqual(start.spans_decommitted, now.spans_decommitted);
            try testing.expectEqual(start.committed_span_bytes, now.committed_span_bytes);
        }
        try testing.expect(kind.waiting(engine) >= 148 * heap.span_bytes);
    }
}

test "N4: a span committed while more than the budget waits is paid for with the one that has waited longest" {
    for (kinds) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionEngine(&scope);
        engine.setNow(1_000);
        const spans = 3 * MiB / heap.span_bytes;
        var dropped = try Blocks.init(engine, kind, block_bytes, spans);
        defer dropped.deinit();
        try dropped.make();
        dropped.free();
        const waits = kind.waiting(engine);
        const committed = kind.stats(engine).committed_span_bytes;
        const budget = engine.emptySpanBudget(kind.partition());
        try testing.expect(waits > budget);
        // The same task goes on to blocks of another size, which none of them can
        // serve: what is committed stays what it was, down to the budget.
        const size = 2 * block_bytes;
        var next = try Blocks.init(engine, kind, size, (waits - budget) / heap.span_bytes);
        defer next.deinit();
        for (next.all) |*block| {
            block.* = try kind.alloc(engine, size);
            if (kind.stats(engine).committed_span_bytes > committed) return error.CommittedMore;
        }
        try testing.expectEqual(committed, kind.stats(engine).committed_span_bytes);
        try testing.expectEqual(budget, kind.waiting(engine));
        try testing.expectEqual(@as(?heap.SpanState, .decommitted), dropped.state(0));
        try testing.expectEqual(@as(?heap.SpanState, .active), dropped.state(dropped.all.len - 3 * per_span));
        // The budget itself waits on, whatever is committed.
        var more = try Blocks.init(engine, kind, size, 8);
        defer more.deinit();
        try more.make();
        try testing.expectEqual(budget, kind.waiting(engine));
        try testing.expectEqual(committed + 8 * heap.span_bytes, kind.stats(engine).committed_span_bytes);
        more.free();
        next.free();
    }
}

test "N5: never more than 16 MiB of a partition waits, in spans or in runs of several" {
    const most = 16 * MiB;
    for (kinds) |kind| {
        for ([_]usize{ 1, 8 }) |run| {
            errdefer std.debug.print("{t}, runs of {d}\n", .{ kind, run });
            var scope = BrowserScope.init(testing.allocator);
            defer scope.deinit();
            const engine = try productionEngine(&scope);
            engine.setNow(1_000);
            // Blocks that fill a span, or a run, each.
            const size = run * heap.span_bytes;
            const extra = 10;
            const blocks = try testing.allocator.alloc([*]u8, most / size + extra);
            defer testing.allocator.free(blocks);
            for (blocks) |*block| block.* = try kind.alloc(engine, size);
            for (blocks) |block| {
                kind.free(engine, block, size);
                if (kind.waiting(engine) > most) return error.MoreWaits;
            }
            try testing.expectEqual(most, kind.waiting(engine));
            for (blocks, 0..) |block, i| {
                const state: heap.SpanState = if (i < extra) .decommitted else .active;
                try testing.expectEqual(@as(?heap.SpanState, state), engine.spanStateOf(block));
            }
        }
    }
}
