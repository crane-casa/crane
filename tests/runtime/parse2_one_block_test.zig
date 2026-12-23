//! A node is one block of the heap: its Instance, the Instance's stamp and its
//! State (lane parse2, GitHub #680, part C; heap.node_head_bytes says why and
//! what keeps a stale pointer safe, heap.NodeParts where the two parts lie, and
//! parse2_node_parts_test.zig holds that). Any other object is a slot and a block
//! of its own.
//!
//! - C1: a node is one allocation and one free of the node partition, its State
//!   where its Instance's place says, issued zeroed;
//! - C2: a stale pointer to a freed node reads dead, whoever has the block next,
//!   and after its span went back to the OS;
//! - C3: so it does in the bug-finding heap, which makes the span inaccessible;
//! - C4: a freed node's Instance words and State read as the heap fills them,
//!   and its stamp says dead; a write into either while it is free is caught
//!   when the block is issued again;
//! - C5: a node freed twice, by any call, is named, and changes nothing;
//! - C6: the walk over live Instances meets every node and every other object
//!   once, and the counts say how many there are;
//! - C7: what a node is said to hold is its block.

const std = @import("std");
const runtime = @import("runtime");
const testing = std.testing;
const BrowserScope = runtime.BrowserScope;
const SlabAllocator = runtime.SlabAllocator;
const heap = runtime.heap;

const no_methods = .{};

/// A State of `words` words, of `kind` for a node, null for an object that is none.
fn StateOf(comptime words: usize, comptime kind: ?heap.NodeKind) type {
    const Internal = if (kind) |k| struct {
        pub const counted_node = true;
        pub const heap_kind: heap.NodeKind = k;
        words: [words]u64 = @splat(0),
    } else struct { words: [words]u64 = @splat(0) };
    return struct {
        _embedded: Internal,

        const vtable: runtime.VTable = .{ .name = "Parse2OneBlock", .deinit = null, .methods_ptr = &no_methods, .state_size = @sizeOf(@This()), .state_align = @alignOf(@This()), .counted = runtime.lifetime.countedOf(@This()) };

        fn make(scope: *BrowserScope) !*runtime.Instance {
            return scope.slab.allocWithState(&vtable, @This());
        }

        fn stateOf(instance: *runtime.Instance) *@This() {
            return @ptrCast(@alignCast(instance.state));
        }

        fn free(instance: *runtime.Instance) void {
            SlabAllocator.freeWithState(instance, @sizeOf(@This()), @alignOf(@This()));
        }
    };
}

const Element = StateOf(14, .element);
/// Of the element's class, and another bucket.
const Text = StateOf(13, .character_data);
const Event = StateOf(12, null);

const none: ?heap.Violation = null;

fn started(scope: *BrowserScope, config: heap.Config) !*heap.Engine {
    const engine = try scope.heapEngine();
    engine.configureForTest(config);
    engine.checks = .report;
    return engine;
}

test "C1: a node is one block of the node partition, its State where its place says; any other object is two of the objects partition" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.production);
    inline for (.{ Element, Text, Event, StateOf(1, .element), StateOf(1000, .element), StateOf(3000, .other) }, 0..) |State, i| {
        const node = i != 2;
        const before = engine.stats();
        const instance = try State.make(&scope);
        const made = engine.stats();
        if (node) {
            const place: *align(16) runtime.Instance = @alignCast(instance);
            try testing.expectEqual(@intFromPtr(instance.state), @intFromPtr(heap.nodeStateAt(State, place)));
        }
        try testing.expectEqual(if (node) @intFromPtr(instance) else null, if (engine.placeOfState(instance.state)) |place| @intFromPtr(place) else null);
        try testing.expectEqual(if (node) heap.PartitionId.node else .objects, engine.partitionOf(instance).?);
        try testing.expectEqual(before.node.total_allocations + @intFromBool(node), made.node.total_allocations);
        try testing.expectEqual(before.objects.total_allocations + @as(usize, if (node) 0 else 2), made.objects.total_allocations);
        try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(State.stateOf(instance)), 0));
        try testing.expect(SlabAllocator.generationOf(instance) != SlabAllocator.dead_generation);
        try testing.expectEqual(@as(u8, 0), SlabAllocator.lifecycleBitsOf(instance));
        engine.beginTask();
        State.free(instance);
        try testing.expect(engine.isQuarantined(instance) and SlabAllocator.generationOf(instance) == SlabAllocator.dead_generation);
        try testing.expectEqual(@as(usize, if (node) 1 else 2), engine.stats().quarantine_blocks);
        engine.endTask();
        try testing.expectEqual(before.node.live_blocks, engine.stats().node.live_blocks);
        try testing.expectEqual(before.objects.live_blocks, engine.stats().objects.live_blocks);
    }
    try testing.expectEqual(none, engine.takeViolation());
}

test "C2: a stale pointer to a freed node reads dead, then its next occupant's generation, and dead once its span went back" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.production);
    engine.setNow(1_000);
    const count = 400;
    var stale: [count]*runtime.Instance = undefined;
    var generations: [count]u64 = undefined;
    for (&stale, &generations) |*instance, *generation| {
        instance.* = try Element.make(&scope);
        @memset(std.mem.asBytes(Element.stateOf(instance.*)), 0xff);
        generation.* = SlabAllocator.generationOf(instance.*);
    }
    for (stale) |instance| Element.free(instance);
    for (stale) |instance| try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(instance));
    engine.returnClaims();
    // The same blocks again, under generations nobody had.
    var again: [count]*runtime.Instance = undefined;
    for (&again) |*instance| instance.* = try Element.make(&scope);
    for (again, 0..) |instance, i| {
        // The lowest free one first: the order they were made in.
        try testing.expectEqual(stale[i], instance);
        try testing.expect(SlabAllocator.generationOf(stale[i]) > generations[count - 1]);
        @memset(std.mem.asBytes(Element.stateOf(instance)), 0xff);
    }
    for (again) |instance| Element.free(instance);
    _ = engine.decommitAged(1_000 + heap.decommit_age_ms, heap.decommit_age_ms, std.math.maxInt(usize));
    try testing.expectEqual(@as(?heap.SpanState, .decommitted), engine.spanStateOf(stale[0]));
    for (stale) |instance| {
        try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(instance));
        try testing.expectEqual(@as(u8, 0), SlabAllocator.lifecycleBitsOf(instance));
    }
    try testing.expectEqual(none, engine.takeViolation());
}

test "C3: in the bug-finding heap a stale pointer into a span made inaccessible reads dead, and faults nobody" {
    if (!heap.stamps_ask_first) return error.SkipZigTest;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.bug_finding);
    const count = 400;
    var stale: [count]*runtime.Instance = undefined;
    for (&stale) |*instance| instance.* = try Element.make(&scope);
    engine.returnClaims();
    // The lowest first: the span a bucket allocates from next, the lowest with room, stays readable, and every other one is
    // made inaccessible when it empties.
    for (stale) |instance| Element.free(instance);
    try testing.expectEqual(@as(?heap.SpanState, .active), engine.spanStateOf(stale[0]));
    try testing.expectEqual(@as(?heap.SpanState, .retired), engine.spanStateOf(stale[count - 1]));
    for (stale) |instance| {
        try testing.expectEqual(SlabAllocator.dead_generation, SlabAllocator.generationOf(instance));
        try testing.expectEqual(@as(u8, 0), SlabAllocator.lifecycleBitsOf(instance));
    }
    // And nodes made there again are as good as any.
    var again: [count]*runtime.Instance = undefined;
    for (&again) |*instance| instance.* = try Element.make(&scope);
    try testing.expectEqual(@as(?heap.SpanState, .active), engine.spanStateOf(stale[count - 1]));
    for (again) |instance| try testing.expect(SlabAllocator.generationOf(instance) != SlabAllocator.dead_generation);
    for (again) |instance| Element.free(instance);
    try testing.expectEqual(none, engine.takeViolation());
}

test "C4: a freed node reads as the heap fills it, its stamp dead, and a write into it is caught when its block is issued again" {
    for ([_]heap.Config{ heap.Config.production, heap.Config.debug_default }) |config| {
        var scope = BrowserScope.init(testing.allocator);
        defer scope.deinit();
        const engine = try started(&scope, config);
        const fill: u8 = if (config.fill == .zero) 0 else heap.poison_byte;
        // Nowhere, in the Instance, at the State's start and at its end.
        const Written = union(enum) { nothing, instance: usize, state: usize };
        for ([_]Written{ .nothing, .{ .instance = 8 }, .{ .state = 0 }, .{ .state = @sizeOf(Element) - 1 } }) |written| {
            const instance = try Element.make(&scope);
            _ = runtime.instance_lifecycle.markCleanupStarted(instance);
            @memset(std.mem.asBytes(Element.stateOf(instance)), 0x5a);
            const bytes: [*]u8 = @ptrCast(instance);
            const state = std.mem.asBytes(Element.stateOf(instance));
            Element.free(instance);
            try testing.expect(std.mem.allEqual(u8, bytes[0..heap.instance_fill_bytes], fill));
            try testing.expect(std.mem.allEqual(u8, state, fill));
            // Its flags are what they were: a holder may still ask for them.
            try testing.expect(runtime.instance_lifecycle.isCleanupStarted(instance));
            switch (written) {
                .nothing => {},
                .instance => |at| bytes[at] = 0x77,
                .state => |at| state[at] = 0x77,
            }
            engine.returnClaims();
            const again = try Element.make(&scope);
            try testing.expectEqual(instance, again);
            try testing.expectEqual(if (written == .nothing) none else .write_after_free, engine.takeViolation());
            try testing.expectEqual(@as(u8, 0), SlabAllocator.lifecycleBitsOf(again));
            try testing.expect(std.mem.allEqual(u8, std.mem.asBytes(Element.stateOf(again)), 0));
            Element.free(again);
            engine.returnClaims();
        }
    }
}

test "C5: a node freed twice is named by every call, and a free of what is no node's block changes nothing" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.production);
    for ([_]bool{ false, true }) |in_task| {
        if (in_task) engine.beginTask();
        defer if (in_task) engine.endTask();
        const twice = try Element.make(&scope);
        const its_state = twice.state;
        const live = try Element.make(&scope);
        defer Element.free(live);
        Element.free(twice);
        try testing.expectEqual(none, engine.takeViolation());
        const before = engine.stats();
        Element.free(twice);
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        scope.slab.free(twice);
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        SlabAllocator.freeTornDown(&.{});
        // Its State alone, which has no block of its own.
        engine.free(@ptrCast(its_state), @sizeOf(Element), @alignOf(Element));
        try testing.expectEqual(@as(?heap.Violation, .double_free), engine.takeViolation());
        // Inside a block, and under another class.
        engine.free(@ptrFromInt(@intFromPtr(live.state) + 16), @sizeOf(Element), @alignOf(Element));
        try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
        engine.free(@ptrCast(live.state), 4 * @sizeOf(Element), @alignOf(Element));
        try testing.expectEqual(@as(?heap.Violation, .wrong_size), engine.takeViolation());
        engine.freeInstance(@ptrFromInt(@intFromPtr(live) + 16));
        try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
        try testing.expectEqualDeep(before, engine.stats());
        try testing.expect(SlabAllocator.generationOf(live) != SlabAllocator.dead_generation);
    }
}

test "C6: the walk over live Instances meets every node and every other object once" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.production);
    var made: [600]*runtime.Instance = undefined;
    for (&made, 0..) |*instance, i| instance.* = switch (i % 3) {
        0 => try Element.make(&scope),
        1 => try Text.make(&scope),
        else => try Event.make(&scope),
    };
    const free = struct {
        fn one(instance: *runtime.Instance, i: usize) void {
            switch (i % 3) {
                0 => Element.free(instance),
                1 => Text.free(instance),
                else => Event.free(instance),
            }
        }
    }.one;
    engine.beginTask();
    // Every fifth is freed, and held: no live one.
    for (made, 0..) |instance, i| if (i % 5 == 0) free(instance, i);
    var seen: std.AutoHashMapUnmanaged(*runtime.Instance, void) = .empty;
    defer seen.deinit(testing.allocator);
    var live = scope.slab.iterateLive();
    while (live.next()) |instance| try testing.expect(!(try seen.getOrPut(testing.allocator, instance)).found_existing);
    try testing.expectEqual(@as(usize, 480), seen.count());
    for (made, 0..) |instance, i| try testing.expectEqual(i % 5 != 0, seen.contains(instance));
    const stats = scope.slab.stats();
    try testing.expectEqual(@as(usize, 480), stats.currently_allocated);
    try testing.expectEqual(@as(usize, 600), stats.total_allocated);
    try testing.expectEqual(@as(usize, 600), stats.peak_allocated);
    // The arena counts States: the heads of the nodes' blocks are none.
    try testing.expectEqual(@as(usize, 480), scope.arena.stats().live_blocks);
    const bytes = 160 * (@sizeOf(Element) + @sizeOf(Text) + @sizeOf(Event) + @sizeOf(usize));
    try testing.expectEqual(@as(usize, bytes), scope.arena.stats().bytes_in_use);
    engine.endTask();
    for (made, 0..) |instance, i| if (i % 5 != 0) free(instance, i);
    try testing.expectEqual(@as(usize, 0), scope.slab.stats().currently_allocated);
    try testing.expectEqual(none, engine.takeViolation());
}

test "C7: what a node is said to hold is its block's bytes" {
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try started(&scope, heap.Config.production);
    inline for (.{ Element, Text, Event, StateOf(100, .element) }) |State| {
        const instance = try State.make(&scope);
        engine.beginTask();
        const said = SlabAllocator.heldBytes(instance.vtable);
        State.free(instance);
        // Held whole by the quarantine, which counts blocks.
        try testing.expectEqual(said, engine.stats().quarantine_bytes);
        engine.endTask();
    }
}
