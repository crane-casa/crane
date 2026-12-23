//! State blocks and Instance slots taken from their spans a word of the slot
//! map at a time (lane parse2 round 4 part D, GitHub #735), not a block at a
//! time.
//!
//! A bucket CLAIMS the free slots of one word of one of its spans - up to 32 -
//! and issues them one after another, lowest first: the span search, the
//! slot-map scan and the span's counts are paid once for the word. It replaced
//! the magazine, a LIFO stack of the blocks a bucket had released last.
//!
//! What must not change, and is pinned here: a held slot is in no claim, so no
//! block comes back before the quarantine lets it go; one released meanwhile
//! waits for a later claim, so it comes back LATER than it did (the magazine
//! gave it to the next allocation); a slot claimed and not issued is no one's
//! block - its free is caught, a write into it is caught at its issue, and no
//! count, walk or report knows it; no claim outlives an idle turn or belongs to
//! a thread; and which half of a size class an interface's nodes go to stays a
//! draw.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

/// An element's State, as the heap sees it (tests/runtime/hard1_state_heap_test.zig): of a node's block, whose Instance's
/// place nobody uses when a State is made alone. The next slot's State lies beside it (heap.NodeParts).
const ElementInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [14]u64 = @splat(0),
};
const ElementState = struct { _embedded: ElementInternal };
const element_block = heap.node_head_bytes + @sizeOf(ElementState);

/// An Event's: no node, 112 bytes.
const EventState = struct { words: [14]u64 = @splat(0) };

const no_methods = .{};
/// A slot of the Instance bucket, and a block for the engine's word alone (runtime.Instance.engineWord).
const slot_vtable: runtime.VTable = .{ .name = "Parse2Claim", .deinit = null, .methods_ptr = &no_methods };

/// The slots of one word of a slot map: two bits a slot.
const word_slots = 32;

fn productionScope(scope: *BrowserScope) !*heap.Engine {
    const engine = try scope.heapEngine();
    engine.configureForTest(heap.Config.production);
    return engine;
}

test "C1: a block the quarantine holds is never the next one, whatever the bucket has claimed" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.beginTask();
    var made: [3 * word_slots]*EventState = undefined;
    for (&made) |*event| event.* = try scope.arena.create(EventState);
    var held: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer held.deinit(testing.allocator);
    // One in three, in every word, the word being issued from included.
    for (made, 0..) |event, i| {
        if (i % 3 != 0) continue;
        try held.put(testing.allocator, @intFromPtr(event), {});
        scope.arena.destroy(EventState, event);
    }
    var more: [6 * word_slots]*EventState = undefined;
    for (&more) |*event| {
        event.* = try scope.arena.create(EventState);
        try testing.expect(!held.contains(@intFromPtr(event.*)));
    }
    var addresses = held.keyIterator();
    while (addresses.next()) |address| try testing.expect(engine.isQuarantined(@ptrFromInt(address.*)));
    for (made, 0..) |event, i| if (i % 3 != 0) scope.arena.destroy(EventState, event);
    for (more) |event| scope.arena.destroy(EventState, event);
    engine.endTask();
}

/// One block made and freed, then a word's worth made: the freed one comes
/// back last of them, not first.
fn freedBlockWaits(scope: *BrowserScope, engine: *heap.Engine, in_task: bool) !void {
    if (in_task) engine.beginTask();
    const freed = try scope.arena.create(EventState);
    const address = @intFromPtr(freed);
    scope.arena.destroy(EventState, freed);
    if (in_task) engine.endTask();
    try testing.expect(!engine.isQuarantined(freed));
    var made: [word_slots]*EventState = undefined;
    for (&made, 0..) |*event, i| {
        event.* = try scope.arena.create(EventState);
        // The rest of the word the freed block was issued from, then - the
        // next claim - the lowest free slot: the freed one.
        try testing.expectEqual(i == word_slots - 1, @intFromPtr(event.*) == address);
    }
    for (made) |event| scope.arena.destroy(EventState, event);
}

test "C2: a block its task's end releases is issued after the slots its bucket had claimed, not before" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    try freedBlockWaits(&scope, engine, true);
}

test "C3: a block freed outside a task is issued after the slots its bucket had claimed: later than from a stack of released blocks" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    try freedBlockWaits(&scope, engine, false);
}

test "C4: a free of a slot claimed and not issued yet is caught, and the slot is issued once" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    const first = try scope.arena.create(EventState);
    // The slot after it: claimed with it, issued next.
    const next: *EventState = @ptrFromInt(@intFromPtr(first) + @sizeOf(EventState));
    for ([_]bool{ false, true }) |in_task| {
        if (in_task) engine.beginTask();
        scope.arena.destroy(EventState, next);
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        if (in_task) engine.endTask();
    }
    const second = try scope.arena.create(EventState);
    const third = try scope.arena.create(EventState);
    try testing.expectEqual(next, second);
    try testing.expect(third != second and third != first);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    for ([_]*EventState{ first, second, third }) |event| scope.arena.destroy(EventState, event);
}

const Worker = struct {
    scope: *BrowserScope,
    event: *EventState = undefined,
    instance: *runtime.Instance = undefined,
    failed: bool = false,

    fn run(self: *Worker) void {
        self.event = self.scope.arena.create(EventState) catch return self.fail();
        self.instance = self.scope.slab.alloc(&slot_vtable) catch return self.fail();
    }

    fn fail(self: *Worker) void {
        self.failed = true;
    }
};

test "C5: what a thread's allocation claimed is the bucket's, not the thread's: the next blocks after it ends are the rest of the claim, and idle gives back what is left" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.setNow(1_000);
    var worker: Worker = .{ .scope = &scope };
    const thread = try std.Thread.spawn(.{}, Worker.run, .{&worker});
    thread.join();
    try testing.expect(!worker.failed);
    // The thread is gone; its blocks' neighbours are issued here, in order.
    const event = try scope.arena.create(EventState);
    const instance = try scope.slab.alloc(&slot_vtable);
    try testing.expectEqual(@intFromPtr(worker.event) + @sizeOf(EventState), @intFromPtr(event));
    try testing.expectEqual(@intFromPtr(worker.instance) + heap.instance_slot_bytes, @intFromPtr(instance));
    scope.arena.destroy(EventState, worker.event);
    scope.arena.destroy(EventState, event);
    scope.slab.free(worker.instance);
    scope.slab.free(instance);
    // 30 slots of each word were never issued. The spans go back all the same.
    _ = engine.decommitAged(10_000, heap.decommit_age_ms, std.math.maxInt(usize));
    const after = engine.stats().objects;
    try testing.expectEqual(@as(usize, 0), after.live_blocks);
    try testing.expectEqual(@as(usize, 0), after.committed_span_bytes);
}

const CountNodes = struct {
    seen: usize = 0,
    fn visit(self: *CountNodes, _: heap.LiveNode) void {
        self.seen += 1;
    }
};

const CountLines = struct {
    blocks: usize = 0,
    fn line(self: *CountLines, l: heap.LeakLine) void {
        self.blocks += l.count;
    }
};

test "C6: every issue writes its own slot's state: counts, walks and the leak report know the blocks issued and none of the claimed" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default, heap.Config.bug_finding }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        engine.configureForTest(config);
        var elements: [word_slots + 8]*ElementState = undefined;
        var instances: [word_slots + 8]*runtime.Instance = undefined;
        for (&elements, &instances, 1..) |*element, *instance, n| {
            element.* = try scope.arena.create(ElementState);
            instance.* = try scope.slab.alloc(&slot_vtable);
            const s = engine.stats();
            try testing.expectEqual(n, s.node.live_blocks);
            try testing.expectEqual(n * element_block, s.node.requested_bytes);
            try testing.expectEqual(n, s.node.total_allocations);
            try testing.expectEqual(@as(usize, 0), s.node.total_reissued);
            // An Instance's slot, and the block of its engine's word.
            try testing.expectEqual(2 * n, s.objects.live_blocks);
            const slab = scope.slab.stats();
            // A node's block is an Instance's place too, whoever made it.
            try testing.expectEqual(2 * n, slab.currently_allocated);
            try testing.expectEqual(2 * n, slab.peak_allocated);
            var walk: CountNodes = .{};
            try testing.expectEqual(n, engine.forEachLiveNode(&walk, CountNodes.visit));
            try testing.expectEqual(n, walk.seen);
            var live: usize = 0;
            var slots = scope.slab.iterateLive();
            while (slots.next()) |_| live += 1;
            try testing.expectEqual(n, live);
            var lines: CountLines = .{};
            try testing.expectEqual(2 * n, engine.leakReport(&lines, CountLines.line));
            try testing.expectEqual(2 * n, lines.blocks);
            // The word's slots past the last issued: claimed, every one.
            const claimed = (n + word_slots - 1) / word_slots * word_slots - n;
            for (0..claimed + 1) |k| {
                const past = @intFromPtr(element.*) + (k + 1) * @sizeOf(ElementState);
                try testing.expectEqual(k < claimed, engine.isClaimed(@ptrFromInt(past)));
            }
        }
        for (elements, instances) |element, instance| {
            scope.arena.destroy(ElementState, element);
            scope.slab.free(instance);
        }
        const s = engine.stats();
        try testing.expectEqual(@as(usize, 0), s.node.live_blocks + s.objects.live_blocks);
        try testing.expectEqual(@as(usize, 0), s.node.requested_bytes + s.objects.requested_bytes);
        try testing.expectEqual(@as(usize, 2 * elements.len), scope.slab.stats().peak_allocated);
    }
}

test "C7: blocks of every size, spans of them, are distinct, aligned, zeroed and inside their spans" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    var made: std.ArrayListUnmanaged([]u8) = .empty;
    defer made.deinit(testing.allocator);
    const sizes = [_]usize{ 1, 16, 24, 40, 96, 112, 128, 200, 320, 512, 1000, 2048, 3000, 4096, 6000, 8192, 12_000, 16_384 };
    // Twice: the second time every block is a reissue, with holes left by
    // blocks kept from the first.
    var random = std.Random.DefaultPrng.init(0x651);
    for (0..2) |_| {
        for (sizes) |size| {
            const slots = heap.span_bytes / heap.classes.Classes.bytes(heap.classes.classOf(size, 8).?);
            for (0..2 * slots + 1) |_| {
                const block = (try engine.alloc(.objects, size, 8, null, 0))[0..size];
                for (block) |byte| try testing.expectEqual(@as(u8, 0), byte);
                @memset(block, 0xff);
                try made.append(testing.allocator, block);
            }
        }
        std.mem.sort([]u8, made.items, {}, struct {
            fn below(_: void, a: []u8, b: []u8) bool {
                return @intFromPtr(a.ptr) < @intFromPtr(b.ptr);
            }
        }.below);
        for (made.items[0 .. made.items.len - 1], made.items[1..]) |a, b|
            try testing.expect(@intFromPtr(a.ptr) + a.len <= @intFromPtr(b.ptr));
        for (made.items) |block| {
            const at = @intFromPtr(block.ptr) % heap.span_bytes;
            try testing.expect(at + block.len <= heap.span_bytes);
            try testing.expectEqual(@as(usize, 0), at % 16);
        }
        var kept: usize = 0;
        for (made.items) |block| {
            if (random.random().uintLessThan(u8, 4) == 0) {
                made.items[kept] = block;
                kept += 1;
            } else engine.free(block.ptr, block.len, 8);
        }
        made.shrinkRetainingCapacity(kept);
    }
    for (made.items) |block| engine.free(block.ptr, block.len, 8);
    try testing.expectEqual(@as(usize, 0), engine.stats().objects.live_blocks);
}

test "C8: a write through a pointer kept past the free, into a slot already claimed for its next issue, is caught when it is issued" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.bug_finding }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        engine.configureForTest(config);
        engine.checks = .report;
        const a = try scope.arena.create(EventState);
        const b = try scope.arena.create(EventState);
        const c = try scope.slab.alloc(&slot_vtable);
        const d = try scope.slab.alloc(&slot_vtable);
        scope.arena.destroy(EventState, a);
        scope.arena.destroy(EventState, b);
        scope.slab.free(c);
        scope.slab.free(d);
        engine.returnClaims();
        // The two freed slots are the next claim, and nothing never issued is.
        try testing.expectEqual(a, try scope.arena.create(EventState));
        try testing.expectEqual(c, try scope.slab.alloc(&slot_vtable));
        try testing.expect(engine.isClaimed(b) and engine.isClaimed(d));
        try testing.expect(!engine.isClaimed(@ptrFromInt(@intFromPtr(b) + @sizeOf(EventState))));
        try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
        b.words[13] = 0xdead_beef;
        try testing.expectEqual(b, try scope.arena.create(EventState));
        try testing.expectEqual(@as(?heap.Violation, .write_after_free), engine.takeViolation());
        for (b.words) |word| try testing.expectEqual(@as(u64, 0), word);
        const words: *[3]usize = @ptrCast(d);
        words[2] = 1;
        try testing.expectEqual(d, try scope.slab.alloc(&slot_vtable));
        try testing.expectEqual(@as(?heap.Violation, .write_after_free), engine.takeViolation());
        for ([_]*EventState{ a, b }) |event| scope.arena.destroy(EventState, event);
        for ([_]*runtime.Instance{ c, d }) |instance| scope.slab.free(instance);
        try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    }
}

test "C9: a slot claimed, given back and never issued is no reissue later, and reads as a new one in a poisoning heap" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.bug_finding }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        engine.configureForTest(config);
        engine.checks = .report;
        var made: [word_slots + 4]*ElementState = undefined;
        for (&made, 1..) |*element, n| {
            element.* = try scope.arena.create(ElementState);
            engine.returnClaims();
            try testing.expectEqual(@as(usize, 0), engine.stats().node.total_reissued);
            try testing.expectEqual(n, engine.stats().node.total_allocations);
            // The span keeps no slot for a claim: what is free in it is all
            // but the blocks issued.
            const slots = heap.span_bytes / element_block;
            try testing.expectEqual((slots - n) * element_block, engine.stats().node.free_bytes_in_active_spans);
        }
        // Side by side: giving the claim back lost no slot.
        for (made[0 .. made.len - 1], made[1..]) |a, b|
            try testing.expectEqual(@intFromPtr(a) + @sizeOf(ElementState), @intFromPtr(b));
        try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
        for (made) |element| scope.arena.destroy(ElementState, element);
        engine.returnClaims();
        const again = try scope.arena.create(ElementState);
        try testing.expectEqual(made[0], again);
        try testing.expectEqual(@as(usize, 1), engine.stats().node.total_reissued);
        scope.arena.destroy(ElementState, again);
    }
}

test "C10: any two node interfaces share a random half in half of the Browsers, whatever their sites' addresses" {
    // Sites as a binary lays them out: 16 bytes apart. Every pair of 48, over
    // 4,096 draws: a share outside 45..55% is 6.4 standard deviations off.
    const sites = 48;
    const draws = 4096;
    const base: u32 = 0x0123_4560;
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var together: [sites][sites]u16 = @splat(@splat(0));
    var first_half: [sites]u16 = @splat(0);
    for (0..draws) |_| {
        const draw: heap.HalfDraw = .of(random.random());
        var halves: [sites]usize = undefined;
        for (&halves, 0..) |*half, i| {
            half.* = draw.half(base + @as(u32, @intCast(i)) * 16);
            try testing.expect(half.* < heap.random_buckets);
        }
        for (0..sites) |i| {
            first_half[i] += @intFromBool(halves[i] == 0);
            for (0..i) |j| together[i][j] += @intFromBool(halves[i] == halves[j]);
        }
    }
    for (0..sites) |i| {
        try testing.expect(first_half[i] > draws * 45 / 100 and first_half[i] < draws * 55 / 100);
        for (0..i) |j| {
            errdefer std.debug.print("sites {d} and {d} share a half in {d} of {d} draws\n", .{ i, j, together[i][j], draws });
            try testing.expect(together[i][j] > draws * 45 / 100 and together[i][j] < draws * 55 / 100);
        }
    }
}

fn Sized(comptime words: usize, comptime node: bool) type {
    const Internal = struct {
        pub const counted_node = node;
        pub const heap_kind: heap.NodeKind = .element;
        words: [words]u64 = @splat(0),
    };
    return if (node) struct { _embedded: Internal } else struct { _embedded: struct { words: [words]u64 = @splat(0) } };
}

test "C11: an Instance and its State made in one call are zeroed, whatever the State's size, new or reissued, and a write after either's free is caught" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    // Sizes that end in a pair of words and that do not, the longest the
    // issue checks inline and past it, the largest class, and a run of spans.
    inline for (.{ 1, 2, 3, 4, 5, 6, 7, 12, 13, 14, 25, 63, 64, 65, 300, 2048, 2049 }) |words| {
        inline for (.{ false, true }) |node| {
            const State = Sized(words, node);
            comptime std.debug.assert(@sizeOf(State) == words * 8);
            const vtable: runtime.VTable = .{ .name = "Parse2Sized", .deinit = null, .methods_ptr = &no_methods, .state_size = @sizeOf(State), .state_align = @alignOf(State), .counted = comptime runtime.lifetime.countedOf(State) };
            errdefer std.debug.print("a State of {d} words, a node's: {}\n", .{ words, node });
            const first = try scope.slab.allocWithState(&vtable, State);
            const second = try scope.slab.allocWithState(&vtable, State);
            for ([_]*runtime.Instance{ first, second }) |instance| {
                const state: *State = @ptrCast(@alignCast(instance.state));
                try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), 0));
                try testing.expectEqual(&vtable, instance.vtable);
                try testing.expectEqual(if (node) heap.PartitionId.node else .objects, engine.partitionOf(state).?);
                @memset(std.mem.asBytes(state), 0x5a);
            }
            const first_state = first.state;
            const second_state: *State = @ptrCast(@alignCast(second.state));
            runtime.SlabAllocator.freeWithState(first, @sizeOf(State), @alignOf(State));
            runtime.SlabAllocator.freeWithState(second, @sizeOf(State), @alignOf(State));
            engine.returnClaims();
            // Written after its free: its last word, which each check must reach.
            second_state._embedded.words[words - 1] = 1;
            const again = try scope.slab.allocWithState(&vtable, State);
            try testing.expectEqual(first, again);
            try testing.expectEqual(first_state, again.state);
            try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
            const last = try scope.slab.allocWithState(&vtable, State);
            try testing.expectEqual(@as(*anyopaque, second_state), last.state);
            try testing.expectEqual(@as(?heap.Violation, .write_after_free), engine.takeViolation());
            for ([_]*runtime.Instance{ again, last }) |instance| {
                const state: *State = @ptrCast(@alignCast(instance.state));
                try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), 0));
                runtime.SlabAllocator.freeWithState(instance, @sizeOf(State), @alignOf(State));
            }
            try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
        }
    }
    const s = engine.stats();
    try testing.expectEqual(@as(usize, 0), s.node.live_blocks + s.objects.live_blocks);
}
