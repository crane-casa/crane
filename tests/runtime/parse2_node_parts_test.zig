//! parse2 (GitHub #877): where the two parts of a node's block lie in the heap (runtime.heap.NodeParts).
//!
//! THE STATES OF NEIGHBOURS LIE BESIDE EACH OTHER, and nothing of another kind lies between them. What walks a page - a
//! collection, a selector, a style update - reads the nodes' States and nothing else, from one to the next, and nearly always
//! in the order they were made. For a day each node's Instance lay in front of its State, 32 bytes that no walk reads: the
//! same walks waited for half as many lines of memory again, and took up to 1.6 times the cycles for the same instructions
//! (`getElementsByTagName()` in a page of 84,000 nodes, 793 to 1,291 million). No count of instructions and no test shows
//! that, so the distance itself is held here. WHOEVER CHANGES THE SHAPE OF A NODE'S BLOCK: what a walk does not read goes
//! somewhere else, not between two States.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const heap = runtime.heap;
const SlabAllocator = runtime.SlabAllocator;

const no_methods = .{};

/// A node's State of `words` words.
fn NodeState(comptime words: usize) type {
    return struct {
        _embedded: struct {
            pub const counted_node = true;
            pub const heap_kind: heap.NodeKind = .element;
            words: [words]u64 = @splat(0),
        },

        const State = @This();
        const vtable: runtime.VTable = .{ .name = "Parse2NodeParts", .deinit = null, .methods_ptr = &no_methods, .state_size = @sizeOf(State), .state_align = @alignOf(State), .counted = runtime.lifetime.countedOf(State) };

        fn make(scope: *runtime.BrowserScope) !*runtime.Instance {
            return scope.slab.allocWithState(&vtable, State);
        }

        fn free(instance: *runtime.Instance) void {
            SlabAllocator.freeWithState(instance, @sizeOf(State), @alignOf(State));
        }

        fn bytes(instance: *runtime.Instance) *[@sizeOf(State)]u8 {
            return @ptrCast(instance.state);
        }
    };
}

/// The sizes of a page's nodes and those about them: a text's, most elements', an anchor's, a document's.
const sizes = .{ 10, 11, 12, 13, 14, 16, 20, 40, 273 };

test "the States of nodes made one after another lie beside each other, with nothing between them" {
    inline for (sizes) |words| {
        const State = NodeState(words);
        var scope = runtime.BrowserScope.init(testing.allocator);
        defer scope.deinit();
        var nodes: [600]*runtime.Instance = undefined;
        for (&nodes) |*node| node.* = try State.make(&scope);
        defer for (nodes) |node| State.free(node);
        // What the State alone takes of the heap, which hands out 16 bytes at a time.
        const alone = std.mem.alignForward(usize, @sizeOf(State), 16);
        try testing.expectEqual(heap.node_head_bytes + alone, SlabAllocator.nodeBytes(@sizeOf(State), @alignOf(State)));
        // The slots of a span are handed out in their order: a node and the next lie in one span or in two.
        const slots = heap.span_bytes / (heap.node_head_bytes + alone);
        var beside: usize = 0;
        for (nodes[0 .. nodes.len - 1], nodes[1..]) |one, next| {
            const from = @intFromPtr(one.state);
            const to = @intFromPtr(next.state);
            if (from / heap.span_bytes != to / heap.span_bytes) continue;
            if (to - from != alone) {
                std.log.err("the States of two neighbours, {d} bytes each, lie {d} bytes apart", .{ alone, to - from });
                return error.SomethingLiesBetweenTwoStates;
            }
            beside += 1;
        }
        try testing.expect(beside >= nodes.len - 1 - (nodes.len / slots + 1));
    }
}

test "the two parts of a span's blocks lie inside it and never on one another, in every class, and each says where the other is" {
    const Classes = heap.classes.Classes;
    const span: usize = 7 * heap.span_bytes;
    for (0..Classes.count) |class| {
        const block = Classes.bytes(class);
        // The smallest block a node can have: its Instance's place, and one byte.
        if (block <= heap.node_head_bytes) continue;
        const parts: heap.NodeParts = .of(block);
        const slots = heap.span_bytes / block;
        const state_bytes = block - heap.node_head_bytes;
        // One alone in its span has no neighbour.
        if (slots > 1) try testing.expectEqual(state_bytes, parts.apart());
        try testing.expect(parts.statesAt() >= slots * heap.node_head_bytes and parts.statesAt() + slots * state_bytes <= heap.span_bytes);
        try testing.expectEqual(@as(usize, 0), parts.statesAt() % heap.classes.natural_alignment);
        for (0..slots) |slot| {
            const state = stateAt(parts, span + slot * heap.node_head_bytes);
            try testing.expectEqual(span + parts.statesAt() + slot * parts.apart(), state);
            try testing.expectEqual(slot, parts.slotOfState(slots, state - span).?);
            try testing.expectEqual(null, parts.slotOfState(slots, state - span + 8));
        }
        // Not among the Instances, nor past the last.
        try testing.expectEqual(null, parts.slotOfState(slots, 0));
        try testing.expectEqual(null, parts.slotOfState(slots, parts.statesAt() + slots * parts.apart()));
    }
    // A node past the classes has its spans to itself.
    const alone: heap.NodeParts = .ofState(3 * heap.span_bytes, 8);
    try testing.expectEqual(span + heap.node_head_bytes, stateAt(alone, span));
}

/// `NodeParts.stateOf` of a place that is a number: nothing is read there.
fn stateAt(parts: heap.NodeParts, place: usize) usize {
    return @intFromPtr(parts.stateOf(@as(*align(16) const anyopaque, @ptrFromInt(place))));
}

test "the heap finds a node by its place and by its State, and by no other address" {
    const State = NodeState(14);
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = try scope.heapEngine();
    engine.checks = .report;
    var nodes: [200]*runtime.Instance = undefined;
    for (&nodes) |*node| node.* = try State.make(&scope);
    for (nodes) |node| {
        try testing.expectEqual(@intFromPtr(node), @intFromPtr(engine.placeOfState(node.state).?));
        try testing.expectEqual(null, engine.placeOfState(node));
        try testing.expectEqual(null, engine.placeOfState(State.bytes(node)[16..]));
        const place: *align(16) runtime.Instance = @alignCast(node);
        try testing.expectEqual(@intFromPtr(node.state), @intFromPtr(heap.nodeStateAt(State, place)));
    }
    engine.beginTask();
    // A State's address is no node's place, whichever slot it would be the place of.
    for (nodes[0..64]) |node| {
        engine.nodeFrees().free(@ptrCast(node.state), @sizeOf(State), @alignOf(State));
        try testing.expectEqual(@as(?heap.Violation, .invalid_free), engine.takeViolation());
    }
    for (nodes) |node| {
        const state = State.bytes(node);
        State.free(node);
        try testing.expect(engine.isQuarantined(node) and engine.isQuarantined(state) and !engine.isQuarantined(state[8..]));
    }
    engine.endTask();
    try testing.expectEqual(@as(?heap.Violation, null), engine.takeViolation());
}

test "each node's State is its own: what is written into one is in no other's, nor in an Instance" {
    inline for (sizes) |words| {
        const State = NodeState(words);
        var scope = runtime.BrowserScope.init(testing.allocator);
        defer scope.deinit();
        var nodes: [300]*runtime.Instance = undefined;
        for (&nodes, 0..) |*node, i| {
            node.* = try State.make(&scope);
            @memset(State.bytes(node.*), @truncate(i));
        }
        for (nodes, 0..) |node, i| {
            try testing.expect(std.mem.allEqual(u8, State.bytes(node), @truncate(i)));
            try testing.expectEqual(&State.vtable, node.vtable);
            try testing.expect(SlabAllocator.generationOf(node) != SlabAllocator.dead_generation);
        }
        for (nodes) |node| State.free(node);
    }
}
