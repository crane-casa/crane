//! A list gives its nodes in runs, and says where a node is (GitHub #864): a static one, whose nodes a tree keeps or a hold for each
//! (node_holds.ListNodes, #934), and the links of a collection (live_collections). From every start and for every room they give what an
//! index at a time gives, and nothing from a node on that is gone. (A parent's children: ins653_child_index_test.zig.)

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;
const ListNodes = dom.node_holds.ListNodes;
const live_collections = dom.live_collections;

const count = 9;

/// `list` beside `nodes`, the ones it was made of; the one at `gone` stands no more.
fn expectRuns(list: anytype, nodes: []const *NodeBase, gone: ?usize) !void {
    var given: [count + 3]*const NodeBase = undefined;
    for (0..nodes.len + 2) |from| {
        const end = if (gone) |at| if (at >= from) at else nodes.len else nodes.len;
        const wanted = nodes[@min(from, end)..end];
        for (0..given.len + 1) |room| {
            errdefer std.debug.print("from {d}, room for {d}\n", .{ from, room });
            const written = list.run(from, given[0..room]);
            try testing.expectEqual(@min(wanted.len, room), written);
            for (given[0..written], wanted[0..written]) |node, other| try testing.expect(node == other);
        }
        for (nodes, 0..) |node, at| {
            errdefer std.debug.print("the node at {d} from {d}\n", .{ at, from });
            try testing.expectEqual(if (from > at or gone == at) null else @as(?u32, @intCast(at)), list.placeOf(node, from));
        }
    }
}

const Links = struct {
    links: []const live_collections.Link,

    fn run(self: Links, from: usize, nodes: []*const NodeBase) u32 {
        return live_collections.runOf(self.links, from, nodes);
    }

    fn placeOf(self: Links, node: *const NodeBase, from: usize) ?u32 {
        return live_collections.placeOf(self.links, node, from);
    }
};

/// A document whose root has `count` elements, `children`, and a Text between each two.
const Page = struct {
    nodes: real_nodes.Nodes,
    document: *runtime.Instance,
    root: *runtime.Instance,
    children: [count]*NodeBase,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        try self.nodes.open(allocator);
        errdefer self.nodes.close();
        self.document = try self.nodes.document();
        self.root = try self.nodes.element(self.document, "html");
        try self.nodes.append(self.document, self.root);
        for (&self.children) |*child| {
            const made = try self.nodes.element(self.document, "b");
            try self.nodes.append(self.root, made);
            try self.nodes.append(self.root, try self.nodes.text(self.document, "text"));
            child.* = real_nodes.baseOf(made);
        }
    }

    fn find(self: *Page) !*runtime.Instance {
        return interfaces.Document.call_querySelectorAll(self.document, real_nodes.str("b"));
    }

    fn findFew(self: *Page, comptime most: usize) !*runtime.Instance {
        return interfaces.Document.call_querySelectorAll(self.document, real_nodes.str(std.fmt.comptimePrint("b:nth-of-type(-n+{d})", .{most})));
    }
};

fn nodesOf(list: *runtime.Instance) *ListNodes {
    return &list.getState(interfaces.NodeList.State)._embedded.items.fixed;
}

test "a run of a static list's nodes is what an index at a time gives, whoever keeps them" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.nodes.close();
    const list = try page.find();
    defer runtime.gc.onObjectFreed(list);
    const nodes = nodesOf(list);
    try testing.expect(nodes.how.way == .tree and nodes.kept.tree.searched.node == page.document);
    try expectRuns(nodes, &page.children, null);
    try testing.expectEqual(null, nodes.placeOf(real_nodes.baseOf(page.root), 0));
    {
        // The generation of a node that was freed, and whose slot another has now: the searched one's, with which the tree goes.
        nodes.kept.tree.searched.generation +%= 1;
        defer nodes.kept.tree.searched.generation -%= 1;
        var given: [count]*const NodeBase = undefined;
        try testing.expectEqual(0, nodes.run(0, &given));
        for (page.children, 0..) |child, at| {
            try testing.expectEqual(null, nodes.get(at));
            try testing.expectEqual(null, nodes.placeOf(child, 0));
        }
    }
    _ = try interfaces.Node.call_removeChild(page.root, real_nodes.instanceOf(page.children[4]));
    try testing.expect(nodes.how.way == .each);
    try expectRuns(nodes, &page.children, null);
    for (0..count) |at| {
        nodes.kept.each[at].generation +%= 1;
        defer nodes.kept.each[at].generation -%= 1;
        try expectRuns(nodes, &page.children, at);
        try testing.expectEqual(null, nodes.get(at));
    }
}

test "a list of a node or two has their holds in itself, and nobody is told of it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.nodes.close();
    const document = real_nodes.baseOf(page.document);
    // As its Window holds it.
    var window: dom.node_holds.RefHold = .{};
    window.set(page.document);
    defer window.release();
    inline for (0..3) |most| {
        const before = dom.refcount.count(page.children[0]);
        const list = try page.findFew(most);
        const nodes = nodesOf(list);
        try testing.expect(nodes.how.way == .few and nodes.outsideBytes() == 0 and !document.documentBits().tree_lists);
        try expectRuns(nodes, page.children[0..most], null);
        for (0..most) |at| {
            try testing.expectEqual(before + 1, dom.refcount.count(page.children[at]));
            nodes.kept.few[at].generation +%= 1;
            defer nodes.kept.few[at].generation -%= 1;
            try expectRuns(nodes, page.children[0..most], at);
        }
        // Their tree is held by the document: the list's end is no more than the end of its counts.
        try testing.expect(nodes.endsPlainly());
        runtime.gc.onObjectFreed(list);
        try testing.expectEqual(before, dom.refcount.count(page.children[0]));
    }
    const three = try page.findFew(3);
    defer runtime.gc.onObjectFreed(three);
    try testing.expect(nodesOf(three).how.way == .tree and !nodesOf(three).endsPlainly() and document.documentBits().tree_lists);
}

test "a run of a collection's links is what an index at a time gives" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var bases: [count]*NodeBase = undefined;
    var links: [count]live_collections.Link = undefined;
    for (&bases, &links) |*base, *link| {
        base.* = try nodes.bare(.element);
        link.* = .to(base.*.instance());
    }
    try expectRuns(Links{ .links = &.{} }, &.{}, null);
    try expectRuns(Links{ .links = &links }, &bases, null);
    try testing.expectEqual(null, live_collections.placeOf(&links, try nodes.bare(.element), 0));
    for (0..count) |at| {
        links[at].generation +%= 1;
        defer links[at].generation -%= 1;
        try expectRuns(Links{ .links = &links }, &bases, at);
    }
}

test "a removal with no memory to hold a list's nodes one by one keeps them for good, and fails nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.nodes.close();
    const list = try page.find();
    defer runtime.gc.onObjectFreed(list);
    const other = try page.find();
    defer runtime.gc.onObjectFreed(other);
    const document = real_nodes.baseOf(page.document);
    const before = dom.refcount.count(page.children[2]);
    failing.fail_index = failing.alloc_index;
    dom.node_holds.TreeLists.holdEach(document);
    failing.fail_index = std.math.maxInt(usize);
    try testing.expectEqual(2 * count, dom.tree_ordered_map.treeLists(page.document).?.kept_for_good);
    try testing.expectEqual(before + 2, dom.refcount.count(page.children[2]));
    try testing.expect(!document.documentBits().tree_lists);
    _ = try interfaces.Node.call_removeChild(page.root, real_nodes.instanceOf(page.children[2]));
    for ([_]*runtime.Instance{ list, other }) |each| for (page.children, 0..) |child, at| try testing.expect(nodesOf(each).baseAt(at) == child);
}

test "lists that end are forgotten, and those that stand are told" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.nodes.close();
    const first = try page.find();
    defer runtime.gc.onObjectFreed(first);
    // A page that searches again and again, and drops what it found.
    for (0..500) |_| runtime.gc.onObjectFreed(try page.find());
    const last = try page.find();
    defer runtime.gc.onObjectFreed(last);
    const lists = dom.tree_ordered_map.treeLists(page.document).?;
    try testing.expect(lists.entries.capacity <= 32);
    _ = try interfaces.Node.call_removeChild(page.root, real_nodes.instanceOf(page.children[0]));
    try testing.expectEqual(0, lists.entries.items.len);
    for ([_]*runtime.Instance{ first, last }) |list| {
        try testing.expect(nodesOf(list).how.way == .each);
        try expectRuns(nodesOf(list), &page.children, null);
    }
}
