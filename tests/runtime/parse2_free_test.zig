//! An object's free (lane parse2, GitHub #735, part D's second step): its State
//! block and its Instance slot, freed together inside a task, are held in their
//! spans by one short path (heap.Engine.freeInstanceWith). It asks of each what
//! the two frees apart ask, before it changes either, and leaves every free
//! that is not valid to them. A node is one block since GitHub #680's part C
//! (tests/runtime/parse2_one_block_test.zig), held by a path of its own
//! (heap.Engine.NodeFrees): what is asked of the two is asked of it too.
//!
//! - F1: which block an offset is the start of, by one multiplication, for
//!   every class and every offset of a span;
//! - F2: a request's block, by the short way and by its class;
//! - F3: both blocks are held, filled and counted as two frees hold them, and a
//!   node's one as the free of a State holds it;
//! - F4: a free that is not valid is named as before, frees what is valid of the
//!   two, and holds nothing twice;
//! - F5: what is held never passes the cap with objects freed whole, and what was
//!   just freed is held;
//! - F6: outside a task nothing is held;
//! - F7: several nodes freed together are held, filled and counted one by one.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const SlabAllocator = runtime.SlabAllocator;
const heap = runtime.heap;

const no_methods = .{};

/// An Instance and its State freed in one heap call. (Before that call was one
/// short path it was the slab's that issued the Instance.)
fn freeWithState(instance: *runtime.Instance, size: usize, alignment: usize) void {
    if (comptime @hasDecl(heap.classes, "BlockDiv")) {
        SlabAllocator.freeWithState(instance, size, alignment);
    } else SlabAllocator.ownerOf(instance).freeWithState(instance, size, alignment);
}

/// A State whose block is of `words` words, a node's or not: an object that is no node has the engine's word there, before its
/// State.
fn StateOf(comptime words: usize, comptime node: bool) type {
    const Internal = if (node) struct {
        pub const counted_node = true;
        pub const heap_kind: heap.NodeKind = .element;
        words: [words]u64 = @splat(0),
    } else struct { words: [words - 1]u64 = @splat(0) };
    return struct {
        _embedded: Internal,

        const vtable: runtime.VTable = .{ .name = "Parse2Free", .deinit = null, .methods_ptr = &no_methods, .state_size = @sizeOf(@This()), .state_align = @alignOf(@This()), .counted = runtime.lifetime.countedOf(@This()) };

        fn make(scope: *BrowserScope) !*runtime.Instance {
            return scope.slab.allocWithState(&vtable, @This());
        }

        fn free(instance: *runtime.Instance) void {
            freeWithState(instance, @sizeOf(@This()), @alignOf(@This()));
        }

        /// What its State block has before the State: the engine's word, in an object that is no node.
        const head = if (node) 0 else @sizeOf(usize);

        /// The block of the State of an instance of this type.
        fn blockOf(state: *anyopaque) [*]u8 {
            return @as([*]u8, @ptrCast(state)) - head;
        }
    };
}

const Element = StateOf(14, true);
const Text = StateOf(9, true);
const Event = StateOf(14, false);

fn productionScope(scope: *BrowserScope) !*heap.Engine {
    const engine = try scope.heapEngine();
    engine.configureForTest(heap.Config.production);
    engine.checks = .report;
    return engine;
}

const none: ?heap.Violation = null;

test "F1: an offset of a span is the start of a block or of none, for every class and every offset" {
    if (comptime !@hasDecl(heap.classes, "BlockDiv")) return error.NoBlockDiv;
    var bytes: usize = 0;
    for (0..heap.classes.Classes.count) |class| {
        try testing.expect(heap.classes.Classes.bytes(class) > bytes);
        bytes = heap.classes.Classes.bytes(class);
        const div: heap.classes.BlockDiv = .of(@intCast(bytes));
        // The next block's start, and its index.
        var start: usize = 0;
        var index: usize = 0;
        for (0..heap.span_bytes) |offset| {
            const at = div.at(offset);
            if (offset != start) {
                if (at != null) return error.StartsNoBlock;
                continue;
            }
            if (at != index) return error.WrongBlock;
            start += bytes;
            index += 1;
        }
    }
}

test "F2: a request's block by the short way is its class's, for every size and alignment" {
    const classes = heap.classes;
    if (comptime !@hasDecl(classes, "blockBytesOf")) return error.NoShortWay;
    for ([_]usize{ 1, 2, 4, 8, 16, 32, 64, 256, 4096 }) |alignment| {
        for (1..classes.Classes.max_size + 300) |size| {
            const by_class: ?usize = if (classes.classOf(size, alignment)) |class| classes.Classes.bytes(class) else null;
            if (classes.blockBytesOf(size, alignment) != by_class) return error.AnotherBlock;
            const held = runtime.ArenaAllocator.heldBytes(size, alignment);
            const runs = std.mem.alignForward(usize, std.mem.alignForward(usize, size, alignment), heap.span_bytes);
            if (held != by_class orelse runs) return error.HoldsAnotherSize;
        }
        try testing.expectEqual(@as(usize, 0), runtime.ArenaAllocator.heldBytes(0, alignment));
    }
}

test "F3: a State block and its Instance freed together in a task are held, filled and counted as two frees hold them" {
    // 1,020 words: with a node's head before them, the most a block of 8 KiB holds. Thirty of them are less than two passes
    // of the quarantine, so none of them leaves it.
    inline for (.{ 1, 2, 3, 13, 14, 16, 17, 100, 512, 513, 1020 }) |words| {
        inline for (.{ false, true }) |node| {
            const State = StateOf(words, node);
            errdefer std.debug.print("a State of {d} words, a node's: {}\n", .{ words, node });
            // Freed together in one heap, apart in the other.
            var stats: [2]heap.Stats = undefined;
            for (&stats, 0..) |*after, apart| {
                var scope = BrowserScope.init(testing.allocator);
                defer scope.deinit();
                const engine = try productionScope(&scope);
                var instances: [40]*runtime.Instance = undefined;
                for (&instances) |*instance| {
                    instance.* = try State.make(&scope);
                    @memset(std.mem.asBytes(@as(*State, @ptrCast(@alignCast(instance.*.state)))), 0x5a);
                }
                engine.beginTask();
                for (instances[0..30]) |instance| {
                    const state: *State = @ptrCast(@alignCast(instance.state));
                    if (apart == 0) {
                        State.free(instance);
                    } else if (node) {
                        // One block: the heap's free of a State is what it is compared with.
                        scope.arena.destroy(State, state);
                    } else {
                        // The slab frees such an object whole: the heap's two frees are what it is compared with.
                        engine.free(State.blockOf(state), State.head + @sizeOf(State), @alignOf(State));
                        engine.freeInstance(@ptrCast(instance));
                    }
                    try testing.expect(engine.isQuarantined(State.blockOf(state)) and engine.isQuarantined(instance));
                    try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(state), 0));
                    try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(instance)[0..heap.instance_fill_bytes], 0));
                    if (apart == 0) try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(instance));
                }
                after.* = engine.stats();
                try testing.expectEqual(@as(usize, if (node) 30 else 60), after.quarantine_blocks);
                try testing.expectEqual(@as(usize, 10), scope.slab.stats().currently_allocated);
                engine.endTask();
                try testing.expectEqual(@as(usize, 0), engine.stats().quarantine_bytes);
                for (instances[30..]) |instance| State.free(instance);
                try testing.expectEqual(none, engine.takeViolation());
            }
            try testing.expectEqualDeep(stats[1], stats[0]);
        }
    }
}

test "F4: a free of the two that is not valid is named as before, and frees what is valid of them" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    var other_scope = BrowserScope.init(testing.allocator);
    defer other_scope.deinit();
    const other_engine = try productionScope(&other_scope);
    // A State block of 32 bytes has an Instance slot's class.
    const Small = StateOf(4, false);
    const Large = StateOf(16, false);
    const size = Event.head + @sizeOf(Event);
    const elsewhere = try Event.make(&other_scope);
    defer Event.free(elsewhere);
    const satellite = try engine.allocSatellite(size, 8, 0);
    defer engine.freeSatellite(satellite, size, 8);

    engine.beginTask();
    defer engine.endTask();
    // Twice: whole, and through the call that is given the Instance alone.
    inline for (.{ Element, Event }) |State| {
        const instance = try State.make(&scope);
        const state = instance.state;
        State.free(instance);
        try testing.expectEqual(none, engine.takeViolation());
        const held = engine.stats().quarantine_blocks;
        instance.state = state;
        State.free(instance);
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        scope.slab.free(instance);
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        try testing.expectEqual(held, engine.stats().quarantine_blocks);
    }

    const Case = struct { block: [*]u8, size: usize, violation: heap.Violation };
    const wrong = try Large.make(&scope);
    const freed_before = try Event.make(&scope);
    const freed_block = Event.blockOf(freed_before.state);
    engine.free(freed_block, size, 8);
    const another = try Small.make(&scope);
    for ([_]Case{
        // The class of another size: neither block of the pair is that State.
        .{ .block = Large.blockOf(wrong.state), .size = size, .violation = .wrong_size },
        // Freed already, alone.
        .{ .block = freed_block, .size = size, .violation = .double_free },
        // Not a block's start.
        .{ .block = Large.blockOf(wrong.state) + 16, .size = Large.head + @sizeOf(Large), .violation = .invalid_free },
        // An Instance slot, whose class a 32-byte State block has.
        .{ .block = @ptrCast(another), .size = Small.head + @sizeOf(Small), .violation = .invalid_free },
        // A satellite, of the State's class.
        .{ .block = satellite, .size = size, .violation = .invalid_free },
        // Another Browser's.
        .{ .block = Event.blockOf(elsewhere.state), .size = size, .violation = .other_heap },
    }) |case| {
        errdefer std.debug.print("the case of {s}\n", .{@tagName(case.violation)});
        const instance = try Event.make(&scope);
        const own = Event.blockOf(instance.state);
        const before = engine.stats().quarantine_blocks;
        engine.freeInstanceWith(@ptrCast(instance), case.block, case.size, 8);
        try testing.expectEqual(@as(?heap.Violation, case.violation), engine.takeViolation());
        // The slot is a valid free of its own; nothing else was.
        try testing.expectEqual(before + 1, engine.stats().quarantine_blocks);
        try testing.expect(engine.isQuarantined(instance) and !engine.isQuarantined(own));
        engine.free(own, size, 8);
        try testing.expectEqual(none, engine.takeViolation());
    }
    try testing.expectEqual(none, other_engine.takeViolation());
    // What was named is still whole, and its own free is valid.
    for ([_]*runtime.Instance{ wrong, another }) |instance| try testing.expect(!engine.isQuarantined(instance));
    try testing.expect(!engine.isQuarantined(Large.blockOf(wrong.state)) and !engine.isQuarantined(Small.blockOf(another.state)));
    Large.free(wrong);
    Small.free(another);
    engine.freeInstance(@ptrCast(freed_before));
    try testing.expectEqual(none, engine.takeViolation());

    // The slot not valid, the State is: a slot that is not one.
    const lone = try scope.arena.create(Event);
    const slot = try Event.make(&scope);
    defer Event.free(slot);
    const no_slot: *[heap.instance_slot_bytes]u8 = @ptrFromInt(@intFromPtr(slot) + 8);
    const before = engine.stats().quarantine_blocks;
    engine.freeInstanceWith(no_slot, @ptrCast(lone), @sizeOf(Event), @alignOf(Event));
    try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
    try testing.expectEqual(before + 1, engine.stats().quarantine_blocks);
    try testing.expect(engine.isQuarantined(lone));
}

test "F5: with objects freed whole, what is held never passes the cap and the one just freed is held" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    const cap = heap.Config.production_quarantine_cap;
    engine.beginTask();
    var most: usize = 0;
    for (0..3 * cap / (@sizeOf(Element) + heap.instance_slot_bytes)) |i| {
        const instance = if (i % 3 == 0) try Event.make(&scope) else try Element.make(&scope);
        const state = if (i % 3 == 0) Event.blockOf(instance.state) else Element.blockOf(instance.state);
        if (i % 3 == 0) Event.free(instance) else Element.free(instance);
        const held = engine.stats().quarantine_bytes;
        most = @max(most, held);
        if (held > cap or !engine.isQuarantined(instance) or !engine.isQuarantined(state)) return error.NotHeld;
    }
    // And the cap is used, and past it blocks left.
    try testing.expect(most > cap - cap / 8);
    try testing.expect(engine.stats().quarantine_total_evicted > 0);
    engine.endTask();
    try testing.expectEqual(@as(usize, 0), engine.stats().quarantine_blocks);
    try testing.expectEqual(none, engine.takeViolation());
}

test "F6: outside a task, and in one after its end, the two go back to their spans at once" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try productionScope(&scope);
    engine.beginTask();
    engine.endTask();
    const instance = try Element.make(&scope);
    const state = instance.state;
    Element.free(instance);
    try testing.expect(!engine.isQuarantined(instance) and !engine.isQuarantined(state));
    try testing.expectEqual(@as(usize, 0), engine.stats().quarantine_total_held);
    engine.returnClaims();
    const again = try Element.make(&scope);
    try testing.expectEqual(instance, again);
    try testing.expectEqual(state, again.state);
    Element.free(again);
    try testing.expectEqual(none, engine.takeViolation());
}

test "F7: nodes freed together are held, filled and counted as one by one" {
    if (comptime !@hasDecl(heap.Engine, "nodeFrees")) return error.TaskAskedForEach;
    // `freeTornDown` frees what dom.plain_teardown tears down: nodes, here of two sizes.
    // Together in the first heap; one by one in the second.
    var stats: [2]heap.Stats = undefined;
    for (&stats, 0..) |*after, apart| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try productionScope(&scope);
        var instances: [40]*runtime.Instance = undefined;
        var states: [40]*anyopaque = undefined;
        for (&instances, &states, 0..) |*instance, *state, i| {
            instance.* = if (i % 3 == 0) try Text.make(&scope) else try Element.make(&scope);
            state.* = instance.*.state;
            const size: usize = if (i % 3 == 0) @sizeOf(Text) else @sizeOf(Element);
            @memset(@as([*]u8, @ptrCast(state.*))[0..size], 0x5a);
        }
        engine.beginTask();
        if (apart == 0) {
            for (&instances) |instance| SlabAllocator.markTornDown(instance);
            SlabAllocator.freeTornDown(&instances);
        } else for (&instances) |instance| SlabAllocator.freeWithState(instance, instance.vtable.state_size, instance.vtable.state_align);
        try testing.expectEqual(none, engine.takeViolation());
        for (instances, states, 0..) |instance, state, i| {
            try testing.expect(engine.isQuarantined(state) and engine.isQuarantined(instance));
            const size: usize = if (i % 3 == 0) @sizeOf(Text) else @sizeOf(Element);
            try testing.expect(std.mem.allEqual(u8, @as([*]const u8, @ptrCast(state))[0..size], 0));
            try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(instance));
            // Marked before the heap had it: torn down, as after its chain.
            try testing.expectEqual(apart == 0, runtime.instance_lifecycle.isCleanedUp(instance));
        }
        after.* = engine.stats();
        try testing.expectEqual(@as(usize, 40), after.quarantine_blocks);
        // No lock was left taken: the objects partition serves the next.
        const next = try Event.make(&scope);
        Event.free(next);
        engine.endTask();
        SlabAllocator.freeTornDown(&.{});
        // And outside a task each goes back at once.
        const last = [2]*runtime.Instance{ try Element.make(&scope), try Text.make(&scope) };
        SlabAllocator.freeTornDown(&last);
        for (last) |instance| try testing.expect(!engine.isQuarantined(instance));
        try testing.expectEqual(@as(usize, 0), scope.slab.stats().currently_allocated);
        try testing.expectEqual(none, engine.takeViolation());
    }
    try testing.expectEqualDeep(stats[1], stats[0]);
}
