//! ins653 D18 (GitHub #653): an insertion and a removal walk the subtree once. DOM "insert" and
//! "remove" ask four things of every shadow-including inclusive descendant - whether it is
//! connected, its ID and names in its tree scope's maps, its place in the list the insertion and
//! removing steps run over, and (insert steps 10-12) whether it has post-connection steps - and
//! each was a walk of its own. One walk answers the first three before any step runs; a node's
//! insertion steps answer the last as they run.
//!
//! The walks are counted by tree_helpers.ShadowIncludingWalk itself (`walk_count`, in test builds only),
//! with the Debug audit off, which walks again to check each answer. The rest of this file is what
//! the one walk must not lose: a list taken again when a step changed the tree under it, a shadow
//! tree's IDs in its own maps only, and every node's flag when no list can be allocated.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn append(parent: Node, child: Node) !void {
    _ = try interfaces.Node.call_appendChild(parent, child);
}

fn remove(parent: Node, child: Node) !void {
    _ = try interfaces.Node.call_removeChild(parent, child);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,
    html: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.html = try self.element("html");
        try append(self.document, self.html);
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
        try append(parent, node);
        return node;
    }

    fn withId(self: *Page, parent: Node, name: []const u8, id: []const u8) !Node {
        const node = try self.element(name);
        try interfaces.Element.set_id(node, str(id));
        try append(parent, node);
        return node;
    }

    fn byId(self: *Page, id: []const u8) !?Node {
        return interfaces.Document.call_getElementById(self.document, str(id));
    }
};

test "an insertion walks a connected subtree once, a removal once, and a leaf's neither" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    // ul > (li > b) x 3: seven nodes.
    const list = try page.element("ul");
    for (0..3) |_| _ = try page.add(try page.add(list, "li"), "b");
    const leaf = try page.element("div");

    var walked: u64 = 0;
    const counting = dom.tree_helpers.walk_count.overrideForTest(&walked);
    defer counting.restore();

    try append(page.html, list);
    try testing.expectEqual(@as(u64, 7), walked);
    walked = 0;
    try remove(page.html, list);
    try testing.expectEqual(@as(u64, 7), walked);
    walked = 0;
    try append(page.html, leaf);
    try testing.expectEqual(@as(u64, 0), walked);
    try remove(page.html, leaf);
    try testing.expectEqual(@as(u64, 0), walked);
}

test "a detached insertion walks the subtree once" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const parent = try page.element("section");
    defer dom.node_creation.destroyUninserted(parent);
    const list = try page.element("ul");
    for (0..3) |_| _ = try page.add(try page.add(list, "li"), "b");

    var walked: u64 = 0;
    const counting = dom.tree_helpers.walk_count.overrideForTest(&walked);
    defer counting.restore();
    try append(parent, list);
    try testing.expectEqual(@as(u64, 7), walked);
    walked = 0;
    try remove(parent, list);
    try testing.expectEqual(@as(u64, 7), walked);
}

/// Post-connection steps for elements with an attribute, and insertion and children changed steps
/// that make one of a node that had none.
const Late = struct {
    var ran: [8]*NodeBase = undefined;
    var count: usize = 0;
    /// What the next insertion step does, and to which node.
    var give: ?*NodeBase = null;
    var adopt_child: ?struct { parent: *NodeBase, child: *NodeBase } = null;
    /// What the next children changed step does.
    var give_after: ?*NodeBase = null;

    fn reset() void {
        count = 0;
        give = null;
        adopt_child = null;
        give_after = null;
    }

    fn setTitle(node: *NodeBase) void {
        interfaces.Element.call_setAttribute(node.instance(), str("title"), .{ .domstring = str("t") }) catch unreachable;
    }

    fn postConnection(node: *NodeBase) bool {
        if (!dom.element_data.mayHaveAttributes(node)) return false;
        ran[count] = node;
        count += 1;
        return true;
    }

    fn insertion(node: *NodeBase) bool {
        if (give == node) {
            give = null;
            setTitle(node);
            return true;
        }
        const adding = adopt_child orelse return false;
        if (adding.parent != node) return false;
        adopt_child = null;
        _ = dom.mutation.append(adding.child, adding.parent) catch unreachable;
        return true;
    }

    fn childrenChanged(parent: *NodeBase, change: dom.mutation.ChildrenChange) bool {
        _ = parent;
        if (change != .inserted) return false;
        const node = give_after orelse return false;
        give_after = null;
        setTitle(node);
        return true;
    }

    fn register() void {
        dom.node_steps.registerPostConnection(.{ .run = &postConnection, .filter = .{ .elements = true, .connected = true, .attributes = true } });
        dom.node_steps.registerInsertion(.{ .run = &insertion });
        dom.node_steps.registerChildrenChanged(.{ .run = &childrenChanged });
    }

    fn expectRan(expected: []const Node) !void {
        try testing.expectEqual(expected.len, count);
        for (expected, ran[0..count]) |node, got| try testing.expectEqual(base(node), got);
    }
};

test "a node's insertion steps say whether it has post-connection steps, and a step that acts makes the batch ask again" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    Late.register();

    // None: the batch has nothing to look for.
    Late.reset();
    const plain = try page.add(page.html, "div");
    _ = plain;
    try Late.expectRan(&.{});

    // Its own facts say so.
    Late.reset();
    const titled = try page.element("div");
    Late.setTitle(base(titled));
    const holder = try page.element("div");
    _ = try page.add(holder, "p");
    try append(holder, titled);
    try append(page.html, holder);
    try Late.expectRan(&.{titled});

    // An insertion step gave the node its first attribute.
    Late.reset();
    const given = try page.element("div");
    Late.give = base(given);
    try append(page.html, given);
    try Late.expectRan(&.{given});

    // An insertion step appended such a node under the inserted one: its own insertion runs its
    // post-connection steps, and so does the outer insertion, whose static node list (step 10)
    // is made after the insertion steps.
    Late.reset();
    const outer = try page.element("div");
    const late = try page.element("div");
    Late.setTitle(base(late));
    Late.adopt_child = .{ .parent = base(outer), .child = base(late) };
    try append(page.html, outer);
    try Late.expectRan(&.{ late, late });

    // The parent's children changed steps gave it one (step 9, before step 10).
    Late.reset();
    const after = try page.element("div");
    Late.give_after = base(after);
    try append(page.html, after);
    try Late.expectRan(&.{after});
}

/// Removing steps that record every node they run for; the first, for `root`, takes `child` out.
const Taking = struct {
    var root: ?*NodeBase = null;
    var child: ?*NodeBase = null;
    var ran: [8]*NodeBase = undefined;
    var count: usize = 0;

    fn removing(node: *NodeBase, old_parent: ?*NodeBase) bool {
        _ = old_parent;
        ran[count] = node;
        count += 1;
        if (root != node) return false;
        root = null;
        dom.mutation.remove(child.?, false) catch unreachable;
        return true;
    }
};

test "the removed node's own steps change its subtree, and only the descendants it still has get theirs" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerRemoving(.{ .run = &Taking.removing });

    const root = try page.element("div");
    const first = try page.add(root, "p");
    const second = try page.add(root, "p");
    try append(page.html, root);
    Taking.count = 0;
    Taking.root = base(root);
    Taking.child = base(first);
    try remove(page.html, root);
    // The root; the child its step removed, in that removal; the child that was left. The one
    // taken out is no descendant any more (DOM remove step 14 reads the tree after step 13).
    try testing.expectEqual(@as(usize, 3), Taking.count);
    try testing.expectEqual(base(root), Taking.ran[0]);
    try testing.expectEqual(base(first), Taking.ran[1]);
    try testing.expectEqual(base(second), Taking.ran[2]);
}

test "the one walk puts a light tree's IDs in its scope's maps and leaves a shadow tree's in its own" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // div#before, a host with a shadow tree (b#shadowed > i#deep), then light children after it.
    const root = try page.element("div");
    _ = try page.withId(root, "p", "before");
    const host = try page.withId(root, "div", "host");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    const shadowed = try page.withId(shadow, "b", "shadowed");
    _ = try page.withId(shadowed, "i", "deep");
    const light = try page.withId(host, "u", "light");
    const last = try page.withId(root, "p", "after");

    for (0..2) |_| {
        try append(page.html, root);
        inline for (.{ root, host, shadow, shadowed, light, last }) |node| try testing.expect(base(node).is_connected);
        try testing.expectEqual(@as(?Node, light), try page.byId("light"));
        try testing.expectEqual(@as(?Node, last), try page.byId("after"));
        try testing.expectEqual(@as(?Node, host), try page.byId("host"));
        try testing.expectEqual(@as(?Node, null), try page.byId("shadowed"));
        try testing.expectEqual(@as(?Node, null), try page.byId("deep"));
        try testing.expectEqual(@as(?Node, shadowed), try interfaces.DocumentFragment.call_getElementById(shadow, str("shadowed")));
        const page_maps = dom.tree_ordered_map.inspect(page.document, .id, "shadowed");
        try testing.expect(page_maps == null or page_maps.?.count == 0);

        try remove(page.html, root);
        inline for (.{ root, host, shadow, shadowed, light, last }) |node| try testing.expect(!base(node).is_connected);
        inline for (.{ "before", "host", "light", "after" }) |id| try testing.expectEqual(@as(?Node, null), try page.byId(id));
        // The shadow root's scope keeps its own, connected or not.
        try testing.expectEqual(@as(?Node, shadowed), try interfaces.DocumentFragment.call_getElementById(shadow, str("shadowed")));
    }
}

test "a subtree whose list cannot be allocated is connected and disconnected whole all the same" {
    var counting = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(counting.allocator());
    defer page.close();
    const root = try page.element("div");
    var nodes: [48]*NodeBase = undefined;
    for (&nodes) |*node| node.* = base(try page.add(root, "p"));
    // Warm what the first insertion and removal make once.
    try append(page.html, root);
    try remove(page.html, root);
    for (nodes) |node| try testing.expect(!node.is_connected);

    counting.fail_index = counting.alloc_index;
    append(page.html, root) catch {};
    counting.fail_index = std.math.maxInt(usize);
    for (nodes) |node| try testing.expect(node.is_connected);
    counting.fail_index = counting.alloc_index;
    remove(page.html, root) catch {};
    counting.fail_index = std.math.maxInt(usize);
    for (nodes) |node| try testing.expect(!node.is_connected);
}

// ---------------------------------------------------------------------------------------------
// D23: the walk lists the nodes from the first that a step is for, so a subtree with none is
// listed nowhere
// ---------------------------------------------------------------------------------------------

test "a subtree no step is for is inserted and removed with no allocation, whatever its size" {
    var counting = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(counting.allocator());
    defer page.close();
    // The audit lists every node.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const detached = try page.element("section");
    defer dom.node_creation.destroyUninserted(detached);

    // 101 nodes, past the walk's buffer (32) and its first heap block: elements with a class or
    // no attribute at all, each with a Text.
    const root = try page.element("ul");
    for (0..50) |i| {
        const item = try page.element("li");
        if (i % 2 == 0) try interfaces.Element.call_setAttribute(item, str("class"), .{ .domstring = str("item") });
        try append(item, try interfaces.Document.call_createTextNode(page.document, str("text")));
        try append(root, item);
    }

    for ([_]Node{ detached, page.html }) |parent| {
        // What the first insertion and removal under this parent make once.
        try append(parent, root);
        try remove(parent, root);
        const leaf = try page.element("li");
        var before = counting.allocations;
        try append(parent, leaf);
        const leaf_insert = counting.allocations - before;
        before = counting.allocations;
        try remove(parent, leaf);
        const leaf_remove = counting.allocations - before;

        before = counting.allocations;
        try append(parent, root);
        try testing.expectEqual(leaf_insert, counting.allocations - before);
        before = counting.allocations;
        try remove(parent, root);
        try testing.expectEqual(leaf_remove, counting.allocations - before);
    }
}

/// Insertion and removing steps for elements with a `title`, which `node_steps` cannot know
/// from the node's kind: the filter names the attribute.
const Titled = struct {
    var inserted: [8]*NodeBase = undefined;
    var inserted_count: usize = 0;
    var removed: [8]*NodeBase = undefined;
    var removed_count: usize = 0;
    /// The node that the step for the first titled one gives a title.
    var give: ?*NodeBase = null;

    fn reset() void {
        inserted_count = 0;
        removed_count = 0;
        give = null;
    }

    fn insertion(node: *NodeBase) bool {
        inserted[inserted_count] = node;
        inserted_count += 1;
        const other = give orelse return false;
        give = null;
        Late.setTitle(other);
        return true;
    }

    fn removing(node: *NodeBase, old_parent: ?*NodeBase) bool {
        _ = old_parent;
        removed[removed_count] = node;
        removed_count += 1;
        const other = give orelse return false;
        give = null;
        Late.setTitle(other);
        return true;
    }

    fn register() void {
        const filter: dom.node_steps.Filter = .{ .elements = true, .named = .of(&.{"title"}) };
        dom.node_steps.registerInsertion(.{ .run = &insertion, .filter = filter });
        dom.node_steps.registerRemoving(.{ .run = &removing, .filter = filter });
    }

    fn expect(ran: []const *NodeBase, expected: []const Node) !void {
        try testing.expectEqual(expected.len, ran.len);
        for (expected, ran) |node, got| try testing.expectEqual(base(node), got);
    }
};

test "the steps run from the first node one is for, and a step that acts brings in the nodes after its own" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    Titled.register();
    // Without the audit, which calls the steps the dispatch skipped too.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();

    for (0..2) |round| {
        const root = try page.element("div");
        const before = try page.add(root, "p");
        const titled = try page.add(before, "b");
        const between = try page.add(root, "p");
        const last = try page.add(root, "p");
        const parent = if (round == 0) page.html else try page.element("section");
        defer if (round == 1) dom.node_creation.destroyUninserted(parent);
        Late.setTitle(base(titled));
        Late.setTitle(base(last));

        // Two of the five have one.
        Titled.reset();
        try append(parent, root);
        try Titled.expect(Titled.inserted[0..Titled.inserted_count], &.{ titled, last });
        try remove(parent, root);
        try Titled.expect(Titled.removed[0..Titled.removed_count], &.{ titled, last });

        // The first one's insertion step gives one to a node after it, and its removing step then
        // to one that the walk passed over, which is before it: no step runs for that one.
        Titled.reset();
        Titled.give = base(between);
        try append(parent, root);
        try Titled.expect(Titled.inserted[0..Titled.inserted_count], &.{ titled, between, last });
        Titled.reset();
        Titled.give = base(before);
        try remove(parent, root);
        try Titled.expect(Titled.removed[0..Titled.removed_count], &.{ titled, between, last });
        // The next insertion finds it.
        Titled.reset();
        try append(parent, root);
        try Titled.expect(Titled.inserted[0..Titled.inserted_count], &.{ before, titled, between, last });
        try remove(parent, root);
    }
}

test "which nodes of a subtree a step is for: their kind's, their parent's kind's, a generic one's" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const Attributes = dom.element_data.Attributes;

    const Case = struct { name: []const u8, inserted: bool, removed: bool };
    // Kinds by hand: a details element has insertion steps and no removing ones, an embed
    // post-connection and removing steps.
    for ([_]Case{
        .{ .name = "div", .inserted = false, .removed = false },
        .{ .name = "a", .inserted = false, .removed = false },
        .{ .name = "details", .inserted = true, .removed = false },
        .{ .name = "embed", .inserted = true, .removed = true },
        .{ .name = "script", .inserted = true, .removed = true },
    }) |case| {
        const node = base(try page.element(case.name));
        defer dom.node_creation.destroyUninserted(node.instance());
        for ([_]bool{ false, true }) |connected| {
            var inserting: dom.node_steps.Due(.insertion) = .init(node, connected, false, null, null);
            try testing.expectEqual(case.inserted, inserting.hasStepFor(node, Attributes.of(node)));
            var removing: dom.node_steps.Due(.removing) = .init(node, connected, false, null, null);
            try testing.expectEqual(case.removed, removing.hasStepFor(node, Attributes.of(node)));
        }
    }

    // A generic step's: autofocus, in a connected tree alone.
    const plain = try page.element("div");
    defer dom.node_creation.destroyUninserted(plain);
    try interfaces.Element.call_setAttribute(plain, str("autofocus"), .{ .domstring = str("") });
    for ([_]bool{ false, true }) |connected| {
        var due: dom.node_steps.Due(.insertion) = .init(base(plain), connected, false, null, null);
        try testing.expectEqual(connected, due.hasStepFor(base(plain), Attributes.of(base(plain))));
    }

    // A media element's children: the parent's kind has a step for each, so every node after one is
    // asked in full - and the root of a removal, whose old parent is one.
    const video = try page.element("video");
    defer dom.node_creation.destroyUninserted(video);
    const child = try page.add(video, "p");
    var due: dom.node_steps.Due(.insertion) = .init(base(video), false, false, null, null);
    try testing.expect(!due.hasStepFor(base(child), Attributes.of(base(child))));
    try testing.expect(due.hasStepFor(base(video), Attributes.of(base(video))));
    try testing.expect(due.hasStepFor(base(child), Attributes.of(base(child))));
    var into: dom.node_steps.Due(.insertion) = .init(base(child), false, false, base(video), null);
    try testing.expect(into.hasStepFor(base(child), Attributes.of(base(child))));
    var out: dom.node_steps.Due(.removing) = .init(base(child), false, true, base(video), null);
    try testing.expect(out.hasStepFor(base(child), Attributes.of(base(child))));
}
