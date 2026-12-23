//! A LayoutNode id cannot outlive its node (GitHub #511; tmp/plans/
//! geo-design.md 2.2). A renderer keeps ids across layouts - its box tree -
//! so an id must never come to name another node: dom.layout_source packs
//! the node's slot with its slab generation, and resolves an id only while
//! the slot still holds the occupant it was made for. Before #511 the id was
//! the Instance's address, which a freed and reissued slot reuses.
//!
//! RED before dom.layout_source (main c850e01ad): there is no
//! `dom.layout_source`; image_sources.layoutNode answers the address.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const real_nodes = @import("real_nodes.zig");

const layout_source = dom.layout_source;

/// Free `node` as the collector does: its teardown, then its storage.
fn free(nodes: *real_nodes.Nodes, node: *runtime.Instance) !void {
    dom.refcount.releaseCreatorReference(real_nodes.baseOf(node));
    node.vtable.deinit.?(node);
    const engine = try nodes.scope.heapEngine();
    engine.beginTask();
    defer engine.endTask();
    runtime.gc.releaseStorage(node);
}

test "an id resolves to its node, its pseudo-elements' ids to the node and their kind" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    const id = layout_source.idOf(div, .none);
    try testing.expect(id.id != 0);
    const found = layout_source.resolve(doc, id) orelse return error.Unresolved;
    try testing.expectEqual(div, found.node);
    try testing.expectEqual(layout_source.Pseudo.none, found.pseudo);
    const before = layout_source.idOf(div, .before);
    try testing.expect(before.id != id.id);
    const found_before = layout_source.resolve(doc, before) orelse return error.Unresolved;
    try testing.expectEqual(div, found_before.node);
    try testing.expectEqual(layout_source.Pseudo.before, found_before.pseudo);
    // The document is a node too; none is no node.
    try testing.expectEqual(doc, (layout_source.resolve(doc, layout_source.nodeId(doc)) orelse return error.Unresolved).node);
    try testing.expectEqual(@as(@TypeOf(layout_source.resolve(doc, .none)), null), layout_source.resolve(doc, .none));
    // image_sources' geometry reads pass the same id.
    try testing.expectEqual(id.id, dom.image_sources.layoutNode(div).id);
}

test "an id kept past its node's end resolves to nothing, even once the slot holds another node" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    const id = layout_source.idOf(div, .none);
    try free(&nodes, div);
    try testing.expect(layout_source.resolve(doc, id) == null);
    // Reissue slots until one lands on the freed one (the slab hands a
    // freed slot to the next Instance of the Browser once its task ended).
    for (0..64) |_| {
        const span = try nodes.element(doc, "span");
        if (span == div) {
            try testing.expect(layout_source.idOf(span, .none).id != id.id);
            break;
        }
    }
    try testing.expect(layout_source.resolve(doc, id) == null);
}

test "the source's reads of an id answer nothing once its node is gone" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    var source = layout_source.Source.init(testing.allocator, &nodes.scope);
    defer source.deinit();
    const reads = source.layoutSource();
    const id = layout_source.idOf(div, .none);
    try testing.expectEqual(layout_source.LayoutNodeKind.element, reads.kind(reads.context, id));
    try free(&nodes, div);
    try testing.expectEqual(layout_source.LayoutNodeKind.none, reads.kind(reads.context, id));
    var out: [4]layout_source.LayoutNode = undefined;
    try testing.expectEqual(@as(u32, 0), reads.children(reads.context, id, &out, out.len));
}

test "a source made before its Browser has a heap resolves the ids of the nodes made after (the platform state is made first)" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    // html.platform_state makes the source as the Browser starts, before
    // its heap is reserved: the window an id names is read when an id is.
    var source = layout_source.Source.init(testing.allocator, &nodes.scope);
    defer source.deinit();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    const reads = source.layoutSource();
    try testing.expectEqual(layout_source.LayoutNodeKind.element, reads.kind(reads.context, layout_source.idOf(div, .none)));
    try testing.expectEqual(layout_source.LayoutNodeKind.document, reads.kind(reads.context, layout_source.nodeId(doc)));
}

test "an id that names no place in the heap's range of nodes - an Instance's address, the old scheme - resolves to nothing, without reading it" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    try testing.expect(layout_source.resolve(doc, .{ .id = @intFromPtr(div) }) == null);
    try testing.expect(layout_source.resolve(doc, .{ .id = 0xffff_ffff_ffff_ffff }) == null);
}

test "the id of the last block of the largest heap names that node and no other" {
    const Heap = runtime.BrowserScope.Heap;
    if (Heap.profile == .pointer32) return error.SkipZigTest;
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const doc = try nodes.document();
    const div = try nodes.element(doc, "div");
    // The last place a node's block can start: the smallest block, ending where the guard at the
    // cage's top begins. Nobody fills 16 GiB of nodes to have it, so the div's own head is written
    // there, its generation with it: two nodes that differ in their place alone.
    const heap = nodes.scope.heap.?;
    const guard: usize = @intCast(Heap.layout.cage_top_guard.offset);
    const span = @max(runtime.heap.span_bytes, std.heap.pageSize());
    try heap.commit(guard - span, span);
    defer heap.retire(guard - span, span) catch {};
    const head = runtime.heap.node_head_bytes;
    const last: *runtime.Instance = @ptrFromInt(heap.at(guard - head - runtime.heap.classes.natural_alignment));
    const written: *[head]u8 = @ptrCast(last);
    @memcpy(written, @as(*const [head]u8, @ptrCast(div)));
    for ([_]layout_source.Pseudo{ .none, .before, .after, .marker }) |pseudo| {
        const id = layout_source.idOf(last, pseudo);
        const found = layout_source.resolve(doc, id) orelse return error.Unresolved;
        try testing.expectEqual(last, found.node);
        try testing.expectEqual(pseudo, found.pseudo);
        const other = layout_source.idOf(div, pseudo);
        try testing.expect(other.id != id.id);
        try testing.expectEqual(div, (layout_source.resolve(doc, other) orelse return error.Unresolved).node);
        // Its place is all of the difference, and none of it is lost: the two are as far apart as the blocks.
        try testing.expectEqual(@as(u64, @intFromPtr(last) - @intFromPtr(div)), ((id.id >> 32) - (other.id >> 32)) * runtime.heap.classes.natural_alignment);
    }
    // One step past the last block of the cage there is no node, and nothing is read there.
    const past = layout_source.idOf(last, .none).id + (@as(u64, Heap.layout.cage_top_guard.bytes / runtime.heap.classes.natural_alignment + 3) << 32);
    try testing.expect(layout_source.resolve(doc, .{ .id = past }) == null);
    // The block is another occupant's, or nobody's: the id names nothing.
    const id = layout_source.idOf(last, .none);
    @memset(written, 0);
    try testing.expect(layout_source.resolve(doc, id) == null);
}
