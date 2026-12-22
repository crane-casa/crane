//! DOM "insert" step 5 and "remove" steps 4 to 7: where a change of a node's children leaves the boundary points of the
//! document's live ranges, and what the ranges cost a change that moves none of them (lane ins653, GitHub #653).
//!
//! A boundary point is a node and an offset, so the steps need the index of the child that comes or goes: its number of
//! preceding siblings, a walk. They need it only for a range with a boundary in that child's own parent. A page with one
//! range - a selection's, an editor's - paid the walk, forwards and backwards, at every change anywhere in the document.
//! Blink, WebKit and Gecko keep the child before a boundary and count its offset when script asks
//! (range_boundary_point.h, RangeBoundaryPoint.h, RangeBoundary.h), so none of them walks here at all.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const instruction_count = @import("instruction_count");
const real_nodes = @import("real_nodes.zig");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const child_index = dom.child_index;
const base = real_nodes.baseOf;

/// Take the last child of `list` out and put it back before the one that is last then.
fn moveLast(list: Node) !void {
    const last = (try interfaces.Node.get_lastChild(list)).?;
    _ = try interfaces.Node.call_removeChild(list, last);
    _ = try interfaces.Node.call_insertBefore(list, last, try interfaces.Node.get_lastChild(list));
}

test "a range that is elsewhere costs a removal and an insertion no walk over the siblings" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);
    const elsewhere = try nodes.element(document, "p");
    _ = try interfaces.Node.call_appendChild(html, elsewhere);
    const list = try nodes.element(document, "ul");
    _ = try interfaces.Node.call_appendChild(html, list);
    const siblings = 20_000;
    for (0..siblings) |_| _ = try interfaces.Node.call_appendChild(list, try nodes.element(document, "li"));

    const alone = try instruction_count.perCall(40, 3, moveLast, .{list});
    const range = try interfaces.Document.call_createRange(document);
    defer runtime.Instance.deinit(range);
    try interfaces.Range.call_setStart(range, elsewhere, 0);
    try testing.expect(dom.document_internals.liveRanges(document).?.count() == 1);
    const with_range = try instruction_count.perCall(40, 3, moveLast, .{list});
    // Not one instruction a sibling: each of the two walks was several.
    if (with_range -| alone >= instruction_count.budget(siblings)) {
        std.debug.print("a removal and an insertion among {d} siblings: {d} instructions, and {d} with a range elsewhere in the document\n", .{ siblings, alone, with_range });
        return error.TestUnexpectedResult;
    }
}

test "a range in the parent has the index from what the parent keeps" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const list = try nodes.element(document, "ul");
    defer dom.node_creation.destroyUninserted(list);
    var items: [40]Node = undefined;
    for (&items) |*item| {
        item.* = try nodes.element(document, "li");
        _ = try interfaces.Node.call_appendChild(list, item.*);
    }
    const range = try interfaces.Document.call_createRange(document);
    defer runtime.Instance.deinit(range);
    try interfaces.Range.call_setEnd(range, list, 40);
    try interfaces.Range.call_setStart(range, list, 30);
    try testing.expectEqual(@as(?u32, null), child_index.keptLength(base(list)));
    // The last child's index is the parent's count, which the first walk leaves with it.
    try moveLast(list);
    try testing.expectEqual(@as(?u32, 40), child_index.keptLength(base(list)));
    try testing.expectEqual(@as(u32, 30), try interfaces.AbstractRange.get_startOffset(range));
    try testing.expectEqual(@as(u32, 40), try interfaces.AbstractRange.get_endOffset(range));
    // And a child asked for its index is where the next one is looked for.
    _ = try interfaces.Node.call_removeChild(list, items[12]);
    try testing.expectEqual(@as(?u32, 12), child_index.keptCursor(base(list)));
    try testing.expectEqual(@as(u32, 29), try interfaces.AbstractRange.get_startOffset(range));
    try testing.expectEqual(@as(u32, 39), try interfaces.AbstractRange.get_endOffset(range));
    _ = try interfaces.Node.call_insertBefore(list, try nodes.element(document, "li"), items[13]);
    try testing.expectEqual(@as(?u32, 13), child_index.keptCursor(base(list)));
    try testing.expectEqual(@as(u32, 30), try interfaces.AbstractRange.get_startOffset(range));
    try testing.expectEqual(@as(u32, 40), try interfaces.AbstractRange.get_endOffset(range));
}

/// A tree and its live ranges' boundary points as plain arrays, changed by the steps as DOM writes them, with every index
/// counted from the children each time.
const Model = struct {
    const Place = struct { node: usize, offset: u32 };
    const node_count = 24;
    const range_count = 5;

    nodes: [node_count]Node = undefined,
    parents: [node_count]?usize = @splat(null),
    children: [node_count]std.ArrayListUnmanaged(usize) = @splat(.empty),
    ranges: [range_count]Node = undefined,
    /// Each range's start and end.
    places: [range_count][2]Place = undefined,

    fn deinit(self: *Model) void {
        for (&self.children) |*list| list.deinit(testing.allocator);
    }

    fn number(self: *const Model, node: Node) usize {
        return std.mem.indexOfScalar(Node, &self.nodes, node).?;
    }

    fn indexOf(self: *const Model, child: usize) u32 {
        return @intCast(std.mem.indexOfScalar(usize, self.children[self.parents[child].?].items, child).?);
    }

    /// Whether `other` is an inclusive descendant of `node`.
    fn holds(self: *const Model, node: usize, other: usize) bool {
        var at: ?usize = other;
        while (at) |current| : (at = self.parents[current]) if (current == node) return true;
        return false;
    }

    /// DOM "remove" `node`: steps 4 to 7, then its links.
    fn remove(self: *Model, node: usize) void {
        const parent = self.parents[node] orelse return;
        const index = self.indexOf(node);
        for (&self.places) |*both| for (both) |*place| {
            if (self.holds(node, place.node)) {
                place.* = .{ .node = parent, .offset = index };
            } else if (place.node == parent and place.offset > index) place.offset -= 1;
        };
        _ = self.children[parent].orderedRemove(index);
        self.parents[node] = null;
    }

    /// DOM "pre-insert" `node` into `parent` before `before`: its steps 2 and 3, "insert" step 5, the removal its step 7.1
    /// makes when it adopts the node, and the links.
    fn insert(self: *Model, node: usize, parent: usize, before: ?usize) !void {
        var child = before;
        if (child == node) {
            const siblings = self.children[parent].items;
            const next = self.indexOf(node) + 1;
            child = if (next < siblings.len) siblings[next] else null;
        }
        if (child) |c| {
            const index = self.indexOf(c);
            for (&self.places) |*both| for (both) |*place| {
                if (place.node == parent and place.offset > index) place.offset += 1;
            };
        }
        self.remove(node);
        try self.children[parent].insert(testing.allocator, if (child) |c| self.indexOf(c) else self.children[parent].items.len, node);
        self.parents[node] = parent;
    }

    fn read(self: *const Model, range: Node) ![2]Place {
        return .{
            .{ .node = self.number(try interfaces.AbstractRange.get_startContainer(range)), .offset = try interfaces.AbstractRange.get_startOffset(range) },
            .{ .node = self.number(try interfaces.AbstractRange.get_endContainer(range)), .offset = try interfaces.AbstractRange.get_endOffset(range) },
        };
    }
};

test "thousands of random insertions and removals leave every boundary point where the steps as written do" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    var model: Model = .{};
    defer model.deinit();
    // The first is connected; six are texts, whose offsets are their data's; one parent grows past what is walked freely.
    const texts = 18;
    for (&model.nodes, 0..) |*node, i| {
        node.* = if (i < texts) try nodes.element(document, "div") else try nodes.text(document, "abcdef");
        dom.refcount.holderRef(base(node.*));
    }
    defer for (model.nodes) |node| dom.refcount.holderDeref(base(node));
    _ = try interfaces.Node.call_appendChild(document, model.nodes[0]);
    for (&model.ranges) |*range| range.* = try interfaces.Document.call_createRange(document);
    defer for (model.ranges) |range| runtime.Instance.deinit(range);
    // Each starts in the document, which is no node of the model.
    for (model.ranges, &model.places) |range, *both| {
        try interfaces.Range.call_setStart(range, model.nodes[0], 0);
        try interfaces.Range.call_setEnd(range, model.nodes[0], 0);
        both.* = try model.read(range);
    }

    var prng = std.Random.DefaultPrng.init(0x653_4_7);
    const random = prng.random();
    var moved: usize = 0;
    for (0..8_000) |step| {
        // Now and then a range is set, anywhere.
        if (step % 6 == 0) {
            const at = random.uintLessThan(usize, Model.range_count);
            for (0..2) |end| {
                const container = random.uintLessThan(usize, Model.node_count);
                const length: u32 = if (container < texts) @intCast(model.children[container].items.len) else 6;
                const offset = random.uintAtMost(u32, length);
                if (end == 0) try interfaces.Range.call_setStart(model.ranges[at], model.nodes[container], offset) else try interfaces.Range.call_setEnd(model.ranges[at], model.nodes[container], offset);
            }
            model.places[at] = try model.read(model.ranges[at]);
        }
        const node = 1 + random.uintLessThan(usize, Model.node_count - 1);
        const before = model.places;
        if (random.uintLessThan(u8, 3) == 0) {
            const parent = model.parents[node] orelse continue;
            _ = try interfaces.Node.call_removeChild(model.nodes[parent], model.nodes[node]);
            model.remove(node);
        } else {
            // Often the first two, so that one has many children.
            const parent = if (random.boolean()) random.uintLessThan(usize, 2) else random.uintLessThan(usize, texts);
            if (model.holds(node, parent)) continue;
            const siblings = model.children[parent].items;
            const at: ?usize = if (siblings.len == 0 or random.uintLessThan(u8, 4) == 0) null else siblings[random.uintLessThan(usize, siblings.len)];
            _ = try interfaces.Node.call_insertBefore(model.nodes[parent], model.nodes[node], if (at) |child| model.nodes[child] else null);
            try model.insert(node, parent, at);
        }
        for (model.ranges, model.places, before, 0..) |range, wanted, was, i| {
            if (!std.meta.eql(wanted, was)) moved += 1;
            const got = try model.read(range);
            if (std.meta.eql(got, wanted)) continue;
            std.debug.print("step {d}, range {d}: {any} for {any}\n", .{ step, i, got, wanted });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expect(moved > 1_000);
}
