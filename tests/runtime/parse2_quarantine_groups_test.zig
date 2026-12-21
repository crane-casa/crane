//! The quarantine's groups (lane parse2 round 4, GitHub #679): freed State
//! blocks and Instance slots are held a slot-map word at a time, not a block
//! at a time.
//!
//! Blocks freed one after another inside a task usually lie side by side - a
//! dropped tree's nodes were made together - so the quarantine keeps ONE entry
//! for the blocks of one word of a span's slot map (32 slots): the span, the
//! word, and which of its slots are held. What a block costs then is its
//! checks, its zeroing and its slot's state; the entry, and its release when
//! the task ends, are paid once for the word.
//!
//! What must not change, and is pinned here: a freed block is held for the
//! rest of its task, up to the cap; past the cap a random BLOCK leaves, never
//! a whole word of neighbours ([ruling parse2-28]); a double free is caught
//! at the call wherever the first free left the block; a write after free is
//! caught when the block is issued again; and what the heap says it holds is
//! what it holds.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const heap = runtime.heap;

/// An element's State, as the heap sees it (tests/runtime/hard1_state_heap_test.zig).
const ElementInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .element;
    words: [14]u64 = @splat(0),
};
const ElementState = struct { _embedded: ElementInternal };

/// A Text's: 96 bytes, of the character-data kind.
const TextInternal = struct {
    pub const counted_node = true;
    pub const heap_kind: heap.NodeKind = .character_data;
    words: [12]u64 = @splat(0),
};
const TextState = struct { _embedded: TextInternal };

/// An Event's: no node.
const EventState = struct { words: [14]u64 = @splat(0) };

const no_methods = .{};
const slot_vtable: runtime.VTable = .{ .name = "Parse2Group", .deinit = null, .methods_ptr = &no_methods };

fn productionScope(scope: *BrowserScope) !*heap.Engine {
    const engine = try scope.heapEngine();
    engine.configureForTest(heap.Config.production);
    return engine;
}

fn cappedScope(scope: *BrowserScope, cap: usize) !*heap.Engine {
    const engine = try scope.heapEngine();
    var config = heap.Config.production;
    config.quarantine_cap = cap;
    engine.configureForTest(config);
    return engine;
}

fn addressOf(block: anytype) usize {
    return @intFromPtr(block);
}

test "G1: a tree's blocks freed last to first are held in one entry per slot-map word, and commit no quarantine page" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    // A tree of 1,200 elements and 1,200 texts, an Instance slot each: about
    // 350 KB, inside the cap.
    const count = 1200;
    const elements = try testing.allocator.alloc(*ElementState, count);
    defer testing.allocator.free(elements);
    const texts = try testing.allocator.alloc(*TextState, count);
    defer testing.allocator.free(texts);
    const slots = try testing.allocator.alloc(*runtime.Instance, 2 * count);
    defer testing.allocator.free(slots);
    for (elements, texts, 0..) |*element, *text, i| {
        element.* = try scope.arena.create(ElementState);
        slots[2 * i] = try scope.slab.alloc(&slot_vtable);
        text.* = try scope.arena.create(TextState);
        slots[2 * i + 1] = try scope.slab.alloc(&slot_vtable);
    }
    engine.beginTask();
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        scope.arena.destroy(TextState, texts[i]);
        scope.slab.free(slots[2 * i + 1]);
        scope.arena.destroy(ElementState, elements[i]);
        scope.slab.free(slots[2 * i]);
    }
    const held = engine.stats();
    try testing.expectEqual(@as(usize, 4 * count), held.quarantine_blocks);
    try testing.expectEqual(@as(usize, 2 * count), held.node.quarantined_blocks);
    try testing.expectEqual(@as(usize, 2 * count), held.objects.quarantined_blocks);
    try testing.expectEqual(@as(usize, count * (112 + 96 + 2 * 32)), held.quarantine_bytes);
    // 4,800 blocks in 150 full words; each span's first and last word may be
    // partly another's, and each element interface draws one of two buckets.
    try testing.expect(engine.quarantine.count <= 4 * count / 32 + 60);
    try testing.expectEqual(@as(usize, 0), held.quarantine_external_bytes);
    engine.endTask();
    const after = engine.stats();
    try testing.expectEqual(@as(usize, 0), after.quarantine_blocks);
    try testing.expectEqual(@as(usize, 0), after.quarantine_bytes);
    try testing.expectEqual(@as(usize, 0), after.node.quarantined_blocks);
    try testing.expectEqual(@as(usize, 0), after.node.live_blocks);
}

test "G2: past the cap, a word's 32 neighbours do not leave the quarantine together" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const cap = 64 * 1024;
    const engine = try cappedScope(&scope, cap);
    engine.prng = std.Random.DefaultPrng.init(0x5eed);
    // Three caps' worth of blocks freed in address order, so nothing but the
    // draw decides which of them are left.
    const per_cap = cap / 112;
    const count = 3 * per_cap;
    const blocks = try testing.allocator.alloc(*ElementState, count);
    defer testing.allocator.free(blocks);
    for (blocks) |*block| block.* = try scope.arena.create(ElementState);
    engine.beginTask();
    for (blocks) |block| scope.arena.destroy(ElementState, block);
    const stats = engine.stats();
    try testing.expect(stats.quarantine_bytes <= cap);
    try testing.expect(stats.quarantine_bytes > cap - 2 * 112);
    // The blocks freed in the second third have seen one to two caps of
    // later frees: each is still held with probability e^-1 to e^-2, on its
    // own. Read in runs of 32 neighbours, about 18 runs: a run goes, or
    // stays, as one only if the draw takes neighbours together.
    var whole: usize = 0;
    var gone: usize = 0;
    var mixed: usize = 0;
    var held: usize = 0;
    var at: usize = per_cap;
    while (at + 32 <= 2 * per_cap) : (at += 32) {
        var n: usize = 0;
        for (blocks[at..][0..32]) |block| n += @intFromBool(engine.isQuarantined(block));
        held += n;
        if (n == 32) whole += 1 else if (n == 0) gone += 1 else mixed += 1;
    }
    try testing.expect(mixed >= 15);
    try testing.expectEqual(@as(usize, 0), whole);
    // All 32 gone on their own: (1 - e^-2)^32, 1% at the oldest run.
    try testing.expect(gone <= 1);
    // And as many held as single draws leave: between e^-2 and e^-1 of them.
    const of: usize = (mixed + gone + whole) * 32;
    try testing.expect(held * 100 > of * 9 and held * 100 < of * 42);
    engine.endTask();
}

test "G3: a double free is caught at the call while the block's word is still filling, after it is full, and after the task ended" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    var blocks: [200]*ElementState = undefined;
    for (&blocks) |*block| block.* = try scope.arena.create(ElementState);
    var texts: [40]*TextState = undefined;
    for (&texts) |*block| block.* = try scope.arena.create(TextState);
    engine.beginTask();
    // The word is still filling.
    scope.arena.destroy(ElementState, blocks[5]);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    scope.arena.destroy(ElementState, blocks[5]);
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    // With other words, spans and kinds freed since.
    for (blocks[100..200]) |block| scope.arena.destroy(ElementState, block);
    for (texts) |block| scope.arena.destroy(TextState, block);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    scope.arena.destroy(ElementState, blocks[5]);
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    scope.arena.destroy(ElementState, blocks[150]);
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    // The failed frees changed nothing that is counted.
    try testing.expectEqual(@as(usize, 1 + 100 + 40), engine.stats().quarantine_blocks);
    engine.endTask();
    scope.arena.destroy(ElementState, blocks[150]);
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    scope.arena.destroy(ElementState, blocks[5]);
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    // The rest are still their owner's.
    for (blocks[0..100], 0..) |block, i| if (i != 5) scope.arena.destroy(ElementState, block);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
}

test "G4: an interior pointer, a wrong size and a wrong kind are caught while the block's word is filling" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    const a = try scope.arena.create(EventState);
    const b = try scope.arena.create(EventState);
    const slot = try scope.slab.alloc(&slot_vtable);
    engine.beginTask();
    scope.arena.destroy(EventState, a);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    const bytes: [*]u8 = @ptrCast(b);
    engine.free(bytes + 16, @sizeOf(EventState), @alignOf(EventState));
    try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
    engine.free(bytes, 2 * @sizeOf(EventState), @alignOf(EventState));
    try testing.expectEqual(@as(?heap.Violation, .wrong_size), engine.takeViolation());
    engine.freeInstance(@ptrCast(bytes));
    try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
    engine.free(@ptrCast(slot), @sizeOf(EventState), @alignOf(EventState));
    try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
    // Neither block left its owner.
    try testing.expectEqual(@as(usize, 1), engine.stats().quarantine_blocks);
    scope.arena.destroy(EventState, b);
    scope.slab.free(slot);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    engine.endTask();
}

test "G5: a write after free into a block held in a word is caught when the block is issued again" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    var blocks: [64]*ElementState = undefined;
    for (&blocks) |*block| block.* = try scope.arena.create(ElementState);
    engine.beginTask();
    for (blocks) |block| scope.arena.destroy(ElementState, block);
    for (blocks) |block| for (block._embedded.words) |word| try testing.expectEqual(@as(u64, 0), word);
    blocks[40]._embedded.words[3] = 0xbad;
    engine.endTask();
    var caught: usize = 0;
    for (0..64) |_| {
        const again = try scope.arena.create(ElementState);
        if (engine.takeViolation()) |v| {
            try testing.expectEqual(heap.Violation.write_after_free, v);
            try testing.expectEqual(addressOf(blocks[40]), addressOf(again));
            caught += 1;
        }
        // Issued zeroed all the same.
        for (again._embedded.words) |word| try testing.expectEqual(@as(u64, 0), word);
    }
    try testing.expectEqual(@as(usize, 1), caught);
    // The same 64 blocks, all issued again.
    for (blocks) |block| scope.arena.destroy(ElementState, block);
}

test "G6: after a task's end the next blocks issued are the lowest free ones, in address order" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    var blocks: [400]*ElementState = undefined;
    for (&blocks) |*block| block.* = try scope.arena.create(ElementState);
    // Freed from the middle outwards and to the top: the order of the frees
    // is not the order of the addresses.
    engine.beginTask();
    var i: usize = 150;
    while (i < 400) : (i += 1) scope.arena.destroy(ElementState, blocks[i]);
    i = 150;
    while (i > 50) {
        i -= 1;
        scope.arena.destroy(ElementState, blocks[i]);
    }
    engine.endTask();
    for (blocks[50..400]) |expected| {
        const again = try scope.arena.create(ElementState);
        try testing.expectEqual(addressOf(expected), addressOf(again));
    }
    for (blocks) |block| scope.arena.destroy(ElementState, block);
}

test "G7: a span whose every block one task freed empties at the task's end, and the bug-finding run makes it inaccessible" {
    {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionScope(&scope);
        const per_span = heap.span_bytes / 112;
        const blocks = try testing.allocator.alloc(*EventState, 3 * per_span);
        defer testing.allocator.free(blocks);
        for (blocks) |*block| block.* = try scope.arena.create(EventState);
        const before = engine.stats().objects.spans_empty;
        engine.beginTask();
        for (blocks) |block| scope.arena.destroy(EventState, block);
        // Held: none is empty yet.
        try testing.expectEqual(before, engine.stats().objects.spans_empty);
        engine.endTask();
        try testing.expectEqual(before + 3, engine.stats().objects.spans_empty);
    }
    {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try scope.heapEngine();
        engine.configureForTest(heap.Config.bug_finding);
        const per_span = heap.span_bytes / 112;
        const blocks = try testing.allocator.alloc(*EventState, 3 * per_span);
        defer testing.allocator.free(blocks);
        for (blocks) |*block| block.* = try scope.arena.create(EventState);
        const keep = blocks[0];
        engine.beginTask();
        for (blocks[1..]) |block| scope.arena.destroy(EventState, block);
        engine.endTask();
        // The first span keeps a block and has room: the two above it are
        // empty and gone.
        try testing.expectEqual(@as(?heap.SpanState, .active), engine.spanStateOf(blocks[1]));
        try testing.expectEqual(@as(?heap.SpanState, .retired), engine.spanStateOf(blocks[per_span + 1]));
        try testing.expectEqual(@as(?heap.SpanState, .retired), engine.spanStateOf(blocks[2 * per_span + 1]));
        scope.arena.destroy(EventState, keep);
    }
}

test "G8: with blocks of many sizes and kinds freed in a shuffled order, what is held is exact and never past the cap" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const cap = 32 * 1024;
    const engine = try cappedScope(&scope, cap);
    engine.checks = .report;
    const Big = struct { words: [130]u64 = @splat(0) };
    const Block = union(enum) { element: *ElementState, text: *TextState, event: *EventState, big: *Big, slot: *runtime.Instance };
    var blocks: [2000]Block = undefined;
    for (&blocks, 0..) |*block, i| block.* = switch (i % 5) {
        0 => .{ .element = try scope.arena.create(ElementState) },
        1 => .{ .text = try scope.arena.create(TextState) },
        2 => .{ .event = try scope.arena.create(EventState) },
        3 => .{ .big = try scope.arena.create(Big) },
        else => .{ .slot = try scope.slab.alloc(&slot_vtable) },
    };
    var shuffle = std.Random.DefaultPrng.init(7);
    shuffle.random().shuffle(Block, &blocks);
    engine.beginTask();
    for (blocks, 0..) |block, i| {
        switch (block) {
            .element => |b| scope.arena.destroy(ElementState, b),
            .text => |b| scope.arena.destroy(TextState, b),
            .event => |b| scope.arena.destroy(EventState, b),
            .big => |b| scope.arena.destroy(Big, b),
            .slot => |b| scope.slab.free(b),
        }
        if (i % 97 != 0) continue;
        const stats = engine.stats();
        try testing.expect(stats.quarantine_bytes <= cap);
        try testing.expectEqual(i + 1, stats.quarantine_total_held);
        try testing.expectEqual(stats.quarantine_blocks, stats.quarantine_total_held - stats.quarantine_total_evicted);
        try testing.expectEqual(stats.quarantine_blocks, stats.node.quarantined_blocks + stats.objects.quarantined_blocks);
        try testing.expectEqual(stats.quarantine_bytes, stats.node.quarantined_bytes + stats.objects.quarantined_bytes);
    }
    // The blocks it says it holds are the ones it holds.
    var held: usize = 0;
    for (blocks) |block| held += @intFromBool(switch (block) {
        inline else => |b| engine.isQuarantined(b),
    });
    try testing.expectEqual(engine.stats().quarantine_blocks, held);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
    engine.endTask();
    const after = engine.stats();
    try testing.expectEqual(@as(usize, 0), after.node.live_blocks + after.objects.live_blocks);
}

test "G9: a purge in the middle of a word - a teardown slice's end - lets the word go, and the rest of it is held after" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    var blocks: [40]*ElementState = undefined;
    for (&blocks) |*block| block.* = try scope.arena.create(ElementState);
    engine.beginTask();
    for (blocks[0..10]) |block| scope.arena.destroy(ElementState, block);
    engine.purge();
    for (blocks[0..10]) |block| try testing.expect(!engine.isQuarantined(block));
    for (blocks[10..20]) |block| scope.arena.destroy(ElementState, block);
    for (blocks[10..20]) |block| try testing.expect(engine.isQuarantined(block));
    try testing.expectEqual(@as(usize, 10), engine.stats().quarantine_blocks);
    // The purged ones may be issued again in the same task; the held may not.
    var again: [10]*ElementState = undefined;
    for (&again) |*made| {
        made.* = try scope.arena.create(ElementState);
        for (blocks[10..20]) |block| try testing.expect(addressOf(made.*) != addressOf(block));
    }
    engine.endTask();
    for (again) |block| scope.arena.destroy(ElementState, block);
    for (blocks[20..]) |block| scope.arena.destroy(ElementState, block);
}

fn freeSlotOnce(slab: *runtime.SlabAllocator, slot: *runtime.Instance) void {
    slab.free(slot);
}

test "G10: another thread's free of an Instance slot the window agent's task holds is caught as a double free" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.checks = .report;
    const slot = try scope.slab.alloc(&slot_vtable);
    const other = try scope.slab.alloc(&slot_vtable);
    engine.beginTask();
    scope.slab.free(slot);
    const thread = try std.Thread.spawn(.{}, freeSlotOnce, .{ &scope.slab, slot });
    thread.join();
    try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
    try testing.expect(engine.isQuarantined(slot));
    try testing.expectEqual(@as(usize, 1), engine.stats().quarantine_blocks);
    engine.endTask();
    scope.slab.free(other);
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
}
