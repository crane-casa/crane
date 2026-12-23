//! DOM "insert" and "remove" read the node document once (GitHub #653, round 5).
//!
//! Nearly every step of the two algorithms first asks the node document something: whether it ever
//! had a live range, an observer, a shadow tree, a kept form owner, a style read; what its counts
//! are; which generic steps its facts leave. Each asked for itself, ten times an insertion and
//! eight times a removal, because a step before it may run script and change the answer. No step
//! runs at all in nearly every change, and while none has, the first answer stands.
//!
//! The reads are counted in NodeBase.documentBase itself (`document_reads`, in test builds only),
//! with the Debug audit off, which asks again to check each answer. The rest of this file is what one
//! read must not lose: what a step that acted has changed.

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
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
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

/// The node document reads of one insertion of `node` before `child` in `parent`, and of its removal.
fn expectOneRead(what: []const u8, parent: Node, node: Node, child: ?Node) !void {
    var reads: u64 = 0;
    const counting = dom.node_base.document_reads.overrideForTest(&reads);
    defer counting.restore();
    _ = try interfaces.Node.call_insertBefore(parent, node, child);
    const inserting = reads;
    reads = 0;
    _ = try interfaces.Node.call_removeChild(parent, node);
    if (inserting <= 1 and reads <= 1) return;
    std.debug.print("{s}: the insertion read the node document {d} times, the removal {d}\n", .{ what, inserting, reads });
    return error.TestUnexpectedResult;
}

test "an insertion and a removal that no step is for read their node document once each" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const list = try page.add(page.html, "ul");
    const first = try page.add(list, "li");
    // More children than a parent keeps no count for, one of them found by its index.
    for (0..12) |_| _ = try page.add(list, "li");
    _ = dom.child_index.item(base(list), 11);

    // Each goes in and comes out again; the Browser's own teardown frees them.
    const plain = try page.element("div");
    const named = try page.element("div");
    try interfaces.Element.set_id(named, str("a"));
    try interfaces.Element.set_className(named, str("b c"));
    const text = try interfaces.Document.call_createTextNode(page.document, str("t"));
    const item = try page.element("li");
    for (0..3) |_| _ = try page.add(try page.add(item, "b"), "i");

    var failed = false;
    const detached = try page.element("section");
    defer dom.node_creation.destroyUninserted(detached);
    for ([_]struct { []const u8, Node, Node, ?Node }{
        .{ "an element", list, plain, null },
        .{ "an element before another", list, plain, first },
        .{ "an element with an ID and a class", list, named, null },
        .{ "a text", first, text, null },
        .{ "a subtree of seven", list, item, first },
        .{ "an element in a detached tree", detached, plain, null },
        .{ "a subtree in a detached tree", detached, item, null },
    }) |case| expectOneRead(case[0], case[1], case[2], case[3]) catch |err| switch (err) {
        error.TestUnexpectedResult => failed = true,
        else => return err,
    };
    try testing.expect(!failed);
}

/// An insertion step and a removing step that give their document a fact it had not, once, and a
/// children changed step for the documents that have it.
const Late = struct {
    var due = false;
    var heard: usize = 0;

    fn act(node: *NodeBase) bool {
        if (!due) return false;
        due = false;
        node.getNodeDocument().?.documentBits().use_trees_seen = true;
        return true;
    }

    fn actOnRemoval(node: *NodeBase, _: ?*NodeBase) bool {
        return act(node);
    }

    fn hear(_: *NodeBase, _: dom.mutation.ChildrenChange) bool {
        heard += 1;
        return false;
    }
};

test "a fact a step gave the document is there for the steps after it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    // The Debug audit runs every step, the ones a filter leaves out too.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    dom.node_steps.registerInsertion(.{ .run = &Late.act });
    dom.node_steps.registerRemoving(.{ .run = &Late.actOnRemoval });
    dom.node_steps.registerChildrenChanged(.{ .run = &Late.hear, .filter = .{ .use_trees_seen = true } });
    const seen = base(page.document).documentBits();
    const child = try page.element("div");
    defer Late.due = false;
    Late.heard = 0;

    // No step gives it: the last step is not for this document.
    _ = try interfaces.Node.call_appendChild(page.html, child);
    _ = try interfaces.Node.call_removeChild(page.html, child);
    try testing.expectEqual(@as(usize, 0), Late.heard);

    // DOM "insert" step 7.7.3 gives it, and step 9 is for a document that has it.
    Late.due = true;
    _ = try interfaces.Node.call_appendChild(page.html, child);
    try testing.expect(seen.use_trees_seen);
    try testing.expectEqual(@as(usize, 1), Late.heard);

    // "Remove" steps 13 and 17, the same.
    seen.use_trees_seen = false;
    Late.due = true;
    _ = try interfaces.Node.call_removeChild(page.html, child);
    try testing.expect(seen.use_trees_seen);
    try testing.expectEqual(@as(usize, 2), Late.heard);
}
