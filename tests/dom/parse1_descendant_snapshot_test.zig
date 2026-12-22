//! parse1 (GitHub #674, [ruling parse1-14]): insert step 7.7 and remove step 14 walk a
//! snapshot of the subtree's shadow-including descendants, taken before any step runs. The
//! snapshot is a buffer of tree_helpers.snapshot_inline_capacity (32) nodes in the caller's
//! frame, then the heap: a snapshot of up to 32 nodes allocates nothing - a 32-node subtree
//! costs what a leaf costs - where the list it replaced allocated from the fifth node, and
//! one of 33 takes the heap path with its steps in the same shadow-including tree order.
//! Insert 7.7's snapshot holds the inserted node too, remove 14's only its descendants.
//!
//! The count is the Browser allocator's (a scope made without a Browser allocates from the
//! allocator it was given: runtime.allocatorOf), wrapped in std.testing.FailingAllocator,
//! read around one appendChild or removeChild of a detached parent. An insertion step and a
//! removing step of the test's own record every node they are run for, so the walk is
//! engaged and its order is checked against DOM 4.2.2's order, walked here by recursion.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, name: []const u8) !Node {
        return interfaces.Document.call_createElement(self.document, str(name), .notPassed());
    }

    fn add(self: *Page, parent: Node, name: []const u8) !Node {
        const node = try self.element(name);
        _ = try interfaces.Node.call_appendChild(parent, node);
        return node;
    }
};

/// What the test's insertion and removing steps saw, in order.
const Seen = struct {
    var nodes: [64]*dom.NodeBase = undefined;
    var count: usize = 0;

    fn reset() void {
        count = 0;
    }

    fn insertion(node: *dom.NodeBase) bool {
        if (count < nodes.len) nodes[count] = node;
        count += 1;
        return true;
    }

    fn removing(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
        _ = old_parent;
        return insertion(node);
    }
};

/// DOM 4.2.2's shadow-including preorder, by recursion: the reference.
fn shadowIncludingOrder(node: Node, out: *std.ArrayListUnmanaged(*dom.NodeBase)) !void {
    try out.append(testing.allocator, dom.instance_bridge.getNodeBase(node).?);
    if (dom.shadow_hosts.rootForHost(node)) |shadow| try shadowIncludingOrder(shadow, out);
    var child = try interfaces.Node.get_firstChild(node);
    while (child) |c| : (child = try interfaces.Node.get_nextSibling(c)) try shadowIncludingOrder(c, out);
}

/// A detached subtree of exactly `size` shadow-including inclusive descendants (size >= 4):
/// a div hosting an open shadow root with two spans, then light p elements with a b each,
/// and an i to make up an odd count.
fn subtree(page: *Page, size: usize) !Node {
    const root = try page.element("div");
    const shadow = try interfaces.Element.call_attachShadow(root, .{ .mode = ._open_ });
    _ = try page.add(shadow, "span");
    _ = try page.add(shadow, "span");
    var made: usize = 4;
    while (made + 2 <= size) : (made += 2) {
        const p = try page.add(root, "p");
        _ = try page.add(p, "b");
    }
    if (made < size) _ = try page.add(root, "i");
    return root;
}

fn expectSeenInOrder(root: Node, size: usize) !void {
    var order: std.ArrayListUnmanaged(*dom.NodeBase) = .empty;
    defer order.deinit(testing.allocator);
    try shadowIncludingOrder(root, &order);
    try testing.expectEqual(size, order.items.len);
    try testing.expectEqual(size, Seen.count);
    try testing.expectEqualSlices(*dom.NodeBase, order.items, Seen.nodes[0..Seen.count]);
}

test "insert 7.7 and remove 14 snapshot up to 32 nodes with no allocation, and a 33-node subtree on the heap in tree order" {
    var counting = std.testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(counting.allocator());
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerInsertion(.{ .run = &Seen.insertion });
    dom.node_steps.registerRemoving(.{ .run = &Seen.removing });

    // A detached parent: no connected step, no post-connection walk, no style.
    const parent = try page.element("section");
    // A first leaf in and out, so nothing made once per document is counted below.
    const warm = try page.element("span");
    _ = try interfaces.Node.call_appendChild(parent, warm);
    _ = try interfaces.Node.call_removeChild(parent, warm);

    // A leaf: what an insertion and a removal allocate with no descendant to keep.
    const leaf = try page.element("span");
    Seen.reset();
    var before = counting.allocations;
    _ = try interfaces.Node.call_appendChild(parent, leaf);
    const leaf_insert = counting.allocations - before;
    try testing.expectEqual(@as(usize, 1), Seen.count);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_removeChild(parent, leaf);
    const leaf_remove = counting.allocations - before;
    try testing.expectEqual(@as(usize, 1), Seen.count);

    // 32 nodes: the buffer holds them all - no more allocations than the leaf's.
    const fits = try subtree(&page, dom.tree_helpers.snapshot_inline_capacity);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_appendChild(parent, fits);
    try testing.expectEqual(leaf_insert, counting.allocations - before);
    try expectSeenInOrder(fits, 32);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_removeChild(parent, fits);
    try testing.expectEqual(leaf_remove, counting.allocations - before);
    try expectSeenInOrder(fits, 32);

    // 33 nodes: insert 7.7's snapshot (inclusive) takes the heap, in the same order. Remove
    // 14's (the root's descendants, without it) is 32 nodes: still the buffer.
    const spills = try subtree(&page, dom.tree_helpers.snapshot_inline_capacity + 1);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_appendChild(parent, spills);
    try testing.expect(counting.allocations - before > leaf_insert);
    try expectSeenInOrder(spills, 33);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_removeChild(parent, spills);
    try testing.expectEqual(leaf_remove, counting.allocations - before);
    try expectSeenInOrder(spills, 33);

    // 34 nodes: remove 14's 33 descendants take the heap too, in the same order.
    const both_spill = try subtree(&page, dom.tree_helpers.snapshot_inline_capacity + 2);
    _ = try interfaces.Node.call_appendChild(parent, both_spill);
    Seen.reset();
    before = counting.allocations;
    _ = try interfaces.Node.call_removeChild(parent, both_spill);
    try testing.expect(counting.allocations - before > leaf_remove);
    try expectSeenInOrder(both_spill, 34);

    // The removed subtrees are parentless and unreferenced: the page's teardown sweeps free
    // them. The parent was never inserted.
    dom.node_creation.destroyUninserted(parent);
}

test "the snapshot keeps the caller's buffer up to its capacity, then every node on the heap in walk order" {
    var counting = std.testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(counting.allocator());
    defer page.close();
    var buffer: [dom.tree_helpers.snapshot_inline_capacity]*dom.NodeBase = undefined;

    for ([_]usize{ 4, 32, 33, 80 }) |size| {
        const root = try subtree(&page, size);
        defer dom.node_creation.destroyUninserted(root);
        const root_base = dom.instance_bridge.getNodeBase(root).?;
        var order: std.ArrayListUnmanaged(*dom.NodeBase) = .empty;
        defer order.deinit(testing.allocator);
        try shadowIncludingOrder(root, &order);

        const before = counting.allocations;
        var inclusive = try dom.tree_helpers.DescendantSnapshot.take(counting.allocator(), &buffer, root_base, .inclusive);
        defer inclusive.deinit(counting.allocator());
        try testing.expectEqual(size > buffer.len, inclusive.onHeap());
        try testing.expectEqual(@as(usize, if (size > buffer.len) 1 else 0), counting.allocations - before);
        try testing.expectEqualSlices(*dom.NodeBase, order.items, inclusive.nodes());

        var buffer2: [dom.tree_helpers.snapshot_inline_capacity]*dom.NodeBase = undefined;
        var exclusive = try dom.tree_helpers.DescendantSnapshot.take(counting.allocator(), &buffer2, root_base, .exclusive);
        defer exclusive.deinit(counting.allocator());
        try testing.expectEqualSlices(*dom.NodeBase, order.items[1..], exclusive.nodes());
    }
}
