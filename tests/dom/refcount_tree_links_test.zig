//! Reference counting, step 3: tree links (docs/refcount-design.md
//! section 7, lane rc3). Still shadow mode: the counts are kept and checked,
//! and decide nothing.
//!
//! Every parent write goes through NodeBase.setParent (the parent bit), and
//! insert, remove, move and adopt keep `subtree_holds` along the
//! host-including chain: a shadow root and a template's contents count in
//! their host's word as a child does. The Document keeps its two counts
//! (decision D6): `referencing_nodes`, the nodes that name it as their node
//! document (WebKit Document::incrementReferencingNodeCount), and
//! `foreign_holds`, its detached trees that something holds.
//!
//! Every node here is held (`Fixture.element`): a node's `subtree_holds` is
//! one for itself and one for each of its children and hosted roots, and a
//! document's `foreign_holds` is the number of its detached trees. The numbers
//! below rely on that. What the words are when some nodes are held and some
//! are not: node650_hold_indicator_test.zig.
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
    body: *runtime.Instance,
    /// A shadow root, freed after the documents (its host's teardown leaves
    /// it to its owner, as tests/dom/shadow_host_flag_test.zig does).
    shadow: ?*runtime.Instance = null,

    fn init(self: *Fixture) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(allocator);
        self.* = .{ .ctx = try runtime.ContextData.init(allocator, .{}), .document = undefined, .other = undefined, .body = undefined };
        self.document = try newDocument(&self.ctx);
        self.other = try newDocument(&self.ctx);
        const html = try element(self.document, "html");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try element(self.document, "body");
        _ = try interfaces.Node.call_appendChild(html, self.body);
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

    /// An element the test makes and KEEPS: it claims the reference the
    /// node was born with (refcount7: a creator that keeps its node, as the
    /// parser's structures do), so each node it makes is held - one hold
    /// per node, which is what these cases count.
    fn element(document: *runtime.Instance, name: []const u8) !*runtime.Instance {
        return kept(try interfaces.Document.call_createElement(document, runtime.DOMString.initInterned(name), .{ .was_passed = false, .value = undefined }));
    }

    fn kept(node: *runtime.Instance) *runtime.Instance {
        _ = refcount.claimCreatorReference(base(node));
        return node;
    }

    /// A detached `div` with two `span` children, made in `document`.
    fn smallTree(document: *runtime.Instance) !*runtime.Instance {
        const div = try element(document, "div");
        _ = try interfaces.Node.call_appendChild(div, try element(document, "span"));
        _ = try interfaces.Node.call_appendChild(div, try element(document, "span"));
        return div;
    }
};

test "a new node names its document: referencing_nodes and foreign_holds rise by one" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const before = counts(f.document).*;
    const div = try Fixture.element(f.document, "div");
    defer dom.node_creation.destroyUninserted(div);
    try std.testing.expectEqual(before.referencing_nodes + 1, counts(f.document).referencing_nodes);
    try std.testing.expectEqual(before.foreign_holds + 1, counts(f.document).foreign_holds);
    try std.testing.expect(base(div).rc_flags.foreign);
    try std.testing.expect(!refcount.hasParentBit(base(div)));
}

test "freeing a detached node takes it out of both counts" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const before = counts(f.document).*;
    const div = try Fixture.smallTree(f.document);
    try std.testing.expectEqual(before.referencing_nodes + 3, counts(f.document).referencing_nodes);
    try std.testing.expectEqual(before.foreign_holds + 1, counts(f.document).foreign_holds);
    dom.node_creation.destroyUninserted(div);
    try std.testing.expectEqual(before.referencing_nodes, counts(f.document).referencing_nodes);
    try std.testing.expectEqual(before.foreign_holds, counts(f.document).foreign_holds);
}

test "appendChild sets the parent bit and makes the subtree one thing held below its parent" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const document_word = base(f.document).subtree_holds;
    const body_word = base(f.body).subtree_holds;
    const foreign = counts(f.document).foreign_holds;
    const div = try Fixture.smallTree(f.document);
    try std.testing.expectEqual(@as(u32, 3), base(div).subtree_holds);
    try std.testing.expectEqual(foreign + 1, counts(f.document).foreign_holds);

    _ = try interfaces.Node.call_appendChild(f.body, div);
    try std.testing.expect(refcount.hasParentBit(base(div)));
    try std.testing.expect(!base(div).rc_flags.foreign);
    try std.testing.expectEqual(body_word + 1, base(f.body).subtree_holds);
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);
    try refcount.verifyTree(base(f.document));
}

test "removeChild clears the parent bit; the removed subtree becomes one of the document's foreign holds" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const div = try Fixture.smallTree(f.document);
    _ = try interfaces.Node.call_appendChild(f.body, div);
    const document_word = base(f.document).subtree_holds;
    const body_word = base(f.body).subtree_holds;
    const foreign = counts(f.document).foreign_holds;

    _ = try interfaces.Node.call_removeChild(f.body, div);
    defer dom.node_creation.destroyUninserted(div);
    try std.testing.expect(!refcount.hasParentBit(base(div)));
    try std.testing.expect(base(div).rc_flags.foreign);
    try std.testing.expectEqual(body_word - 1, base(f.body).subtree_holds);
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try std.testing.expectEqual(foreign + 1, counts(f.document).foreign_holds);
    try refcount.verifyTree(base(f.document));
    try refcount.verifyTree(base(div));
}

test "a fragment's children move out of it: the fragment keeps only itself" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const fragment = Fixture.kept(try interfaces.Document.call_createDocumentFragment(f.document));
    defer dom.node_creation.destroyUninserted(fragment);
    _ = try interfaces.Node.call_appendChild(fragment, try Fixture.element(f.document, "p"));
    _ = try interfaces.Node.call_appendChild(fragment, try Fixture.smallTree(f.document));
    try std.testing.expectEqual(@as(u32, 3), base(fragment).subtree_holds);
    const body_word = base(f.body).subtree_holds;
    const foreign = counts(f.document).foreign_holds;

    _ = try interfaces.Node.call_insertBefore(f.body, fragment, null);
    try std.testing.expectEqual(@as(u32, 1), base(fragment).subtree_holds);
    try std.testing.expectEqual(body_word + 2, base(f.body).subtree_holds);
    // The fragment itself is a held detached tree before and after.
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);
    try refcount.verifyTree(base(f.document));
}

test "replaceChild exchanges one held subtree for another" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const old = try Fixture.smallTree(f.document);
    _ = try interfaces.Node.call_appendChild(f.body, old);
    const replacement = try Fixture.element(f.document, "p");
    const body_word = base(f.body).subtree_holds;
    const foreign = counts(f.document).foreign_holds;

    _ = try interfaces.Node.call_replaceChild(f.body, replacement, old);
    defer dom.node_creation.destroyUninserted(old);
    try std.testing.expectEqual(body_word, base(f.body).subtree_holds);
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);
    try std.testing.expect(!refcount.hasParentBit(base(old)));
    try std.testing.expect(refcount.hasParentBit(base(replacement)));
    try refcount.verifyTree(base(f.document));
}

test "moveBefore moves the subtree between its parents' words; the root's is unchanged" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const a = try Fixture.element(f.document, "section");
    const b = try Fixture.element(f.document, "section");
    _ = try interfaces.Node.call_appendChild(f.body, a);
    _ = try interfaces.Node.call_appendChild(f.body, b);
    const moved = try Fixture.smallTree(f.document);
    _ = try interfaces.Node.call_appendChild(a, moved);
    const document_word = base(f.document).subtree_holds;
    try std.testing.expectEqual(@as(u32, 2), base(a).subtree_holds);

    try interfaces.ParentNode.call_moveBefore(b, moved, null);
    try std.testing.expectEqual(@as(u32, 1), base(a).subtree_holds);
    try std.testing.expectEqual(@as(u32, 2), base(b).subtree_holds);
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try std.testing.expect(refcount.hasParentBit(base(moved)));
    try refcount.verifyTree(base(f.document));
}

test "adoptNode moves a detached tree's references, and the tree, to the new document" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const div = try Fixture.smallTree(f.document);
    defer dom.node_creation.destroyUninserted(div);
    const from = counts(f.document).*;
    const to = counts(f.other).*;

    _ = try interfaces.Document.call_adoptNode(f.other, div);
    try std.testing.expectEqual(from.referencing_nodes - 3, counts(f.document).referencing_nodes);
    try std.testing.expectEqual(from.foreign_holds - 1, counts(f.document).foreign_holds);
    try std.testing.expectEqual(to.referencing_nodes + 3, counts(f.other).referencing_nodes);
    try std.testing.expectEqual(to.foreign_holds + 1, counts(f.other).foreign_holds);
}

test "appending a connected subtree to another document adopts it: it leaves one parent's word and joins the other's" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const div = try Fixture.smallTree(f.document);
    _ = try interfaces.Node.call_appendChild(f.body, div);
    const other_html = try Fixture.element(f.other, "html");
    _ = try interfaces.Node.call_appendChild(f.other, other_html);
    const body_word = base(f.body).subtree_holds;
    const other_word = base(other_html).subtree_holds;
    const foreign = counts(f.document).foreign_holds;
    const other_foreign = counts(f.other).foreign_holds;

    _ = try interfaces.Node.call_appendChild(other_html, div);
    try std.testing.expectEqual(body_word - 1, base(f.body).subtree_holds);
    try std.testing.expectEqual(other_word + 1, base(other_html).subtree_holds);
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);
    try std.testing.expectEqual(other_foreign, counts(f.other).foreign_holds);
    try refcount.verifyTree(base(f.document));
    try refcount.verifyTree(base(f.other));
}

test "a held shadow tree is one thing below its host" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const host = try Fixture.element(f.document, "div");
    _ = try interfaces.Node.call_appendChild(f.body, host);
    const document_word = base(f.document).subtree_holds;
    const body_word = base(f.body).subtree_holds;
    const foreign = counts(f.document).foreign_holds;

    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    f.shadow = shadow;
    try std.testing.expect(base(shadow).rc_flags.hosted);
    try std.testing.expect(!base(shadow).rc_flags.foreign);
    // attachShadow's attachment to its host ended the shadow root's
    // creator's reference (refcount7): the root itself holds nothing.
    try std.testing.expectEqual(@as(u32, 0), refcount.count(base(shadow)));
    try std.testing.expectEqual(@as(u32, 1), base(host).subtree_holds);
    try std.testing.expectEqual(document_word, base(f.document).subtree_holds);
    try std.testing.expectEqual(foreign, counts(f.document).foreign_holds);

    _ = try interfaces.Node.call_appendChild(shadow, try Fixture.smallTree(f.document));
    try std.testing.expectEqual(@as(u32, 1), base(shadow).subtree_holds);
    try std.testing.expectEqual(@as(u32, 2), base(host).subtree_holds);
    try std.testing.expectEqual(body_word, base(f.body).subtree_holds);
    try refcount.verifyTree(base(f.document));

    // The host leaves the document; the shadow tree goes with it.
    _ = try interfaces.Node.call_removeChild(f.body, host);
    try std.testing.expectEqual(body_word - 1, base(f.body).subtree_holds);
    try std.testing.expectEqual(foreign + 1, counts(f.document).foreign_holds);
    try refcount.verifyTree(base(host));
    _ = try interfaces.Node.call_appendChild(f.body, host);
}

test "a template's held contents are one thing below the template, and name the inert document" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const template = try Fixture.element(f.document, "template");
    _ = try interfaces.Node.call_appendChild(f.body, template);
    const content = try interfaces.HTMLTemplateElement.get_content(template);
    try std.testing.expect(base(content).rc_flags.hosted);
    // Hosted by its template, which ended its creator's reference
    // (refcount7): the contents hold nothing of their own.
    try std.testing.expectEqual(@as(u32, 0), refcount.count(base(content)));
    try std.testing.expectEqual(@as(u32, 1), base(template).subtree_holds);
    const inert = (try interfaces.Node.get_ownerDocument(content)).?;
    try std.testing.expect(inert != f.document);
    const inert_counts = counts(inert).*;
    const body_word = base(f.body).subtree_holds;

    const inside = try Fixture.element(inert, "p");
    _ = try interfaces.Node.call_appendChild(content, inside);
    try std.testing.expectEqual(@as(u32, 1), base(content).subtree_holds);
    try std.testing.expectEqual(@as(u32, 2), base(template).subtree_holds);
    try std.testing.expectEqual(body_word, base(f.body).subtree_holds);
    try std.testing.expectEqual(inert_counts.referencing_nodes + 1, counts(inert).referencing_nodes);
    // The paragraph left the inert document's detached roots.
    try std.testing.expectEqual(inert_counts.foreign_holds, counts(inert).foreign_holds);
    try refcount.verifyTree(base(f.document));
}

test "verifyTree catches a count a mutation forgot" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const div = try Fixture.smallTree(f.document);
    _ = try interfaces.Node.call_appendChild(f.body, div);
    try refcount.verifyTree(base(f.document));
    base(div).subtree_holds += 1;
    try std.testing.expectError(error.SubtreeHoldsMismatch, refcount.verifyTree(base(f.document)));
    base(div).subtree_holds -= 1;
    refcount.setParentBit(base(div), false);
    try std.testing.expectError(error.ParentBitMismatch, refcount.verifyTree(base(f.document)));
    refcount.setParentBit(base(div), true);
}
