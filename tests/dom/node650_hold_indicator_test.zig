//! What the word above a held node says (GitHub #650): whether something below
//! is held, never how many. `NodeBase.subtree_holds` is one for the node's own
//! hold and one for each child, shadow root and template contents whose own
//! word is not zero; a document's `foreign_holds` is one for each of its
//! detached trees whose root's word is not zero.
//!
//! So a hold, its end, an insertion or a removal changes the words up to the
//! first ancestor something else keeps, and no word above that one. The totals
//! before this moved every word to the root: each wrapper made and each
//! wrapper that died climbed the whole tree, and wrote its document's count
//! besides. (Scalable NonZero Indicators: Ellen, Lev, Luchangco and Moir,
//! PODC 2007.)
//!
//! Real nodes and no engine: nothing is ever flagged or freed by the counts
//! here (a realm with no agent has no teardown queue), so a tree nothing holds
//! can be held again.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");

const allocator = std.testing.allocator;
const refcount = dom.refcount;
const NodeBase = dom.NodeBase;

fn base(instance: *runtime.Instance) *NodeBase {
    return dom.instance_bridge.getNodeBase(instance).?;
}

fn counts(document: *runtime.Instance) *refcount.DocumentCounts {
    return refcount.documentCounts(document).?;
}

const Fixture = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    other: *runtime.Instance,
    /// A shadow root, freed after the documents: its host's teardown leaves it
    /// to its owner (as refcount_tree_links_test's).
    shadow: ?*runtime.Instance = null,

    fn init(self: *Fixture) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(allocator);
        self.* = .{ .ctx = try runtime.ContextData.init(allocator, .{}), .document = undefined, .other = undefined };
        self.document = try newDocument(&self.ctx);
        self.other = try newDocument(&self.ctx);
    }

    fn newDocument(ctx: *runtime.ContextData) !*runtime.Instance {
        const document = try interfaces.Document.init(allocator, ctx);
        try dom.document_internals.setContentType(document, "text/html");
        try dom.document_internals.setDocumentType(document, .html);
        return document;
    }

    fn deinit(self: *Fixture) void {
        interfaces.Document.deinit(self.document);
        interfaces.Document.deinit(self.other);
        if (self.shadow) |shadow| interfaces.ShadowRoot.deinit(shadow);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    /// An element nothing holds: its creator lets it go.
    fn element(document: *runtime.Instance, name: []const u8) !*runtime.Instance {
        const made = try interfaces.Document.call_createElement(document, runtime.DOMString.initInterned(name), .{ .was_passed = false, .value = undefined });
        refcount.releaseCreatorReference(base(made));
        return made;
    }

    /// `document`'s tree of one element at each of `depth` levels, the deepest
    /// last.
    fn chain(document: *runtime.Instance, comptime depth: usize) ![depth]*runtime.Instance {
        var nodes: [depth]*runtime.Instance = undefined;
        var parent = document;
        for (&nodes) |*node| {
            node.* = try element(document, "div");
            _ = try interfaces.Node.call_appendChild(parent, node.*);
            parent = node.*;
        }
        return nodes;
    }
};

fn words(nodes: anytype) [nodes.len]u32 {
    var read: [nodes.len]u32 = undefined;
    for (nodes, &read) |node, *word| word.* = base(node).subtree_holds;
    return read;
}

test "a hold goes up to the first ancestor something else keeps, and its end comes back from there" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const nodes = try Fixture.chain(f.document, 5);
    const document_word = base(f.document).subtree_holds;
    try std.testing.expectEqual([_]u32{ 0, 0, 0, 0, 0 }, words(nodes));

    // The first hold tells every ancestor.
    refcount.holderRef(base(nodes[4]));
    try std.testing.expectEqual([_]u32{ 1, 1, 1, 1, 1 }, words(nodes));
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);

    // An ancestor's own: it is held below already, so nothing above it moves.
    refcount.holderRef(base(nodes[2]));
    try std.testing.expectEqual([_]u32{ 1, 1, 2, 1, 1 }, words(nodes));

    // A new child of the third node, held: one more thing below that node.
    const beside = try Fixture.element(f.document, "p");
    _ = try interfaces.Node.call_appendChild(nodes[2], beside);
    refcount.holderRef(base(beside));
    try std.testing.expectEqual([_]u32{ 1, 1, 3, 1, 1 }, words(nodes));
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);

    // The deepest hold ends: gone from the two nodes it alone kept.
    refcount.holderDeref(base(nodes[4]));
    try std.testing.expectEqual([_]u32{ 1, 1, 2, 0, 0 }, words(nodes));
    refcount.holderDeref(base(nodes[2]));
    try std.testing.expectEqual([_]u32{ 1, 1, 1, 0, 0 }, words(nodes));
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);

    // The last: gone from all of them.
    refcount.holderDeref(base(beside));
    try std.testing.expectEqual([_]u32{ 0, 0, 0, 0, 0 }, words(nodes));
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try refcount.verifyTree(base(f.document));
}

test "a subtree is one thing below its parent, however many of its nodes are held" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const nodes = try Fixture.chain(f.document, 2);
    const document_word = base(f.document).subtree_holds;
    const foreign = counts(f.document).foreign_holds;

    const list = try Fixture.element(f.document, "ul");
    defer dom.node_creation.destroyUninserted(list);
    var items: [6]*runtime.Instance = undefined;
    for (&items) |*item| {
        item.* = try Fixture.element(f.document, "li");
        _ = try interfaces.Node.call_appendChild(list, item.*);
        refcount.holderRef(base(item.*));
    }
    defer for (items) |item| refcount.holderDeref(base(item));
    // Six held items: the list says six, its document one tree.
    try std.testing.expectEqual(@as(u32, 6), base(list).subtree_holds);
    try std.testing.expectEqual(foreign + 1, counts(f.document).foreign_holds);

    _ = try interfaces.Node.call_appendChild(nodes[1], list);
    try std.testing.expectEqual([_]u32{ 1, 1 }, words(nodes));
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);

    // Kept by itself besides: still one thing below its parent.
    refcount.holderRef(base(nodes[1]));
    try std.testing.expectEqual([_]u32{ 1, 2 }, words(nodes));
    _ = try interfaces.Node.call_removeChild(nodes[1], list);
    try std.testing.expectEqual([_]u32{ 1, 1 }, words(nodes));
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);
    try std.testing.expectEqual(foreign + 1, counts(f.document).foreign_holds);
    refcount.holderDeref(base(nodes[1]));
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try refcount.verifyTree(base(f.document));
    try refcount.verifyTree(base(list));
}

test "a document counts its held detached trees: two joined are one, one adopted is the other document's" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const before = counts(f.document).foreign_holds;
    const other_before = counts(f.other).foreign_holds;
    const first = try Fixture.element(f.document, "div");
    defer dom.node_creation.destroyUninserted(first);
    const second = try Fixture.element(f.document, "div");
    const inner = try Fixture.element(f.document, "b");
    _ = try interfaces.Node.call_appendChild(second, inner);
    // Held by nothing: detached trees of the document, none of them held.
    try std.testing.expectEqual(before, counts(f.document).foreign_holds);

    refcount.holderRef(base(first));
    refcount.holderRef(base(second));
    refcount.holderRef(base(inner));
    try std.testing.expectEqual(before + 2, counts(f.document).foreign_holds);

    // One tree under the other.
    _ = try interfaces.Node.call_appendChild(first, second);
    try std.testing.expectEqual(@as(u32, 2), base(first).subtree_holds);
    try std.testing.expectEqual(before + 1, counts(f.document).foreign_holds);

    _ = try interfaces.Document.call_adoptNode(f.other, first);
    try std.testing.expectEqual(before, counts(f.document).foreign_holds);
    try std.testing.expectEqual(other_before + 1, counts(f.other).foreign_holds);

    refcount.holderDeref(base(inner));
    refcount.holderDeref(base(second));
    try std.testing.expectEqual(other_before + 1, counts(f.other).foreign_holds);
    refcount.holderDeref(base(first));
    try std.testing.expectEqual(other_before, counts(f.other).foreign_holds);
}

test "a shadow root and a template's contents are each one thing below their host" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const nodes = try Fixture.chain(f.document, 1);
    const document_word = base(f.document).subtree_holds;

    const shadow = try interfaces.Element.call_attachShadow(nodes[0], .{ .mode = ._open_ });
    f.shadow = shadow;
    var inside: [3]*runtime.Instance = undefined;
    for (&inside) |*node| {
        node.* = try Fixture.element(f.document, "i");
        _ = try interfaces.Node.call_appendChild(shadow, node.*);
        refcount.holderRef(base(node.*));
    }
    try std.testing.expectEqual(@as(u32, 3), base(shadow).subtree_holds);
    try std.testing.expectEqual(@as(u32, 1), base(nodes[0]).subtree_holds);
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);

    const template = try Fixture.element(f.document, "template");
    _ = try interfaces.Node.call_appendChild(nodes[0], template);
    const contents = try interfaces.HTMLTemplateElement.get_content(template);
    const inert = (try interfaces.Node.get_ownerDocument(contents)).?;
    const part = try Fixture.element(inert, "p");
    _ = try interfaces.Node.call_appendChild(contents, part);
    refcount.holderRef(base(part));
    refcount.holderRef(base(contents));
    try std.testing.expectEqual(@as(u32, 2), base(contents).subtree_holds);
    try std.testing.expectEqual(@as(u32, 1), base(template).subtree_holds);
    try std.testing.expectEqual(@as(u32, 2), base(nodes[0]).subtree_holds);
    try std.testing.expectEqual(document_word + 1, base(f.document).subtree_holds);
    try refcount.verifyTree(base(f.document));

    refcount.holderDeref(base(part));
    refcount.holderDeref(base(contents));
    try std.testing.expectEqual(@as(u32, 1), base(nodes[0]).subtree_holds);
    for (inside) |node| refcount.holderDeref(base(node));
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try refcount.verifyTree(base(f.document));
}

/// A page of nodes in two documents, changed at random: after every change
/// each count is what its own definition says, computed from the links and the
/// holds alone.
const Random = struct {
    f: *Fixture,
    nodes: [count]*runtime.Instance = undefined,
    holds: [count]u32 = @splat(0),
    prng: std.Random.DefaultPrng,

    const count = 28;

    fn pick(self: *Random) usize {
        return self.prng.random().uintLessThan(usize, count);
    }

    /// Whether `below` is `node` or inside it: what a page may not append.
    fn contains(node: *NodeBase, below: *NodeBase) bool {
        var at: ?*NodeBase = below;
        while (at) |current| : (at = refcount.hostIncludingParent(current)) if (current == node) return true;
        return false;
    }

    fn step(self: *Random) !void {
        const random = self.prng.random();
        const index = self.pick();
        const node = self.nodes[index];
        switch (random.uintLessThan(u32, 12)) {
            0...3 => {
                refcount.holderRef(base(node));
                self.holds[index] += 1;
            },
            4...6 => if (self.holds[index] != 0) {
                refcount.holderDeref(base(node));
                self.holds[index] -= 1;
            },
            7, 8 => {
                const parent = self.nodes[self.pick()];
                if (contains(base(node), base(parent))) return;
                _ = try interfaces.Node.call_appendChild(parent, node);
            },
            9 => if (base(node).parent_node) |parent| {
                _ = try interfaces.Node.call_removeChild(@ptrCast(@alignCast(dom.instance_bridge.getInstance(parent).?)), node);
            },
            10 => {
                const parent = self.nodes[self.pick()];
                if (contains(base(node), base(parent))) return;
                // A move the standard refuses (another tree, a node never
                // connected) is an exception, and changes nothing.
                interfaces.ParentNode.call_moveBefore(parent, node, null) catch {};
            },
            else => _ = try interfaces.Document.call_adoptNode(if (random.boolean()) self.f.document else self.f.other, node),
        }
    }

    fn definition(node: *NodeBase) u32 {
        var word: u32 = @intFromBool(refcount.isHeld(node));
        var child = node.firstChild();
        while (child) |at| : (child = at.next_sibling) word += @intFromBool(at.subtree_holds != 0);
        return word;
    }

    /// Whether a node of `node`'s tree is held, by the counts of the nodes
    /// themselves.
    fn anyHeld(node: *NodeBase) bool {
        if (refcount.isHeld(node)) return true;
        var child = node.firstChild();
        while (child) |at| : (child = at.next_sibling) if (anyHeld(at)) return true;
        return false;
    }

    fn check(self: *Random) !void {
        var held_trees = [2]u32{ 0, 0 };
        var trees = [2]u32{ 0, 0 };
        for (self.nodes, self.holds) |instance, held| {
            const node = base(instance);
            try std.testing.expectEqual(held, refcount.count(node));
            try std.testing.expectEqual(definition(node), node.subtree_holds);
            if (node.parent_node != null) continue;
            try std.testing.expectEqual(anyHeld(node), node.subtree_holds != 0);
            const owner: usize = @intFromBool(node.documentInstance().? != self.f.document);
            trees[owner] += 1;
            held_trees[owner] += @intFromBool(node.subtree_holds != 0);
        }
        for ([_]*runtime.Instance{ self.f.document, self.f.other }, held_trees, trees) |document, held, all| {
            try std.testing.expectEqual(held, counts(document).foreign_holds);
            try std.testing.expectEqual(all, counts(document).foreign_roots);
        }
    }
};

test "after any mix of holds, insertions, removals, moves and adoptions every count is what its definition says" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var random: Random = .{ .f = &f, .prng = .init(std.testing.random_seed) };
    for (&random.nodes, 0..) |*node, index| node.* = try Fixture.element(if (index % 4 == 0) f.other else f.document, "div");
    // Each root goes with its tree: a node whose parent goes too is its
    // parent's to free.
    defer {
        var roots: [Random.count]?*runtime.Instance = @splat(null);
        for (random.nodes, &roots) |node, *root| if (base(node).parent_node == null) {
            root.* = node;
        };
        for (roots) |root| if (root) |node| dom.node_creation.destroyUninserted(node);
    }
    try random.check();
    for (0..4000) |at| {
        random.step() catch |err| {
            std.debug.print("node650: step {d} of seed 0x{x} threw {s}\n", .{ at, std.testing.random_seed, @errorName(err) });
            return err;
        };
        random.check() catch |err| {
            std.debug.print("node650: a count is wrong after step {d} of seed 0x{x}\n", .{ at, std.testing.random_seed });
            return err;
        };
    }
    for (random.nodes, &random.holds) |node, *held| while (held.* != 0) : (held.* -= 1) refcount.holderDeref(base(node));
    try random.check();
}
