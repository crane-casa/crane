//! A clone that nobody is told of (impls/Node.zig clonePlain, which `cloneNode` and `importNode` are through the binding's
//! direct path): the copies are made in one pass over the source after one of questions, and what the clone reads of the two
//! documents is kept by the Browser for the next (dom.node_copy Last; GitHub #758). Every shape of a small tree, since the pass
//! ends where the source does and not where its links do; and each thing that is kept, changed between two clones.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const base = real_nodes.baseOf;
const custom_elements = dom.custom_elements;

fn plain(node: Node, document: Node, subtree: bool, fallback_registry: ?Node) !Node {
    return (try dom.node_creation.clonePlain(base(node), document, subtree, fallback_registry)).instance();
}

/// The names under `node`, itself first, each followed by its children in brackets.
fn write(node: *NodeBase, out: *std.ArrayList(u8)) !void {
    try writeName(node, out);
    var child = node.firstChild();
    if (child == null) return;
    try out.append(testing.allocator, '[');
    while (child) |at| : (child = at.next_sibling) {
        if (at.parent_node != node) return error.WrongParent;
        if (at.previousSibling() != null and at.previousSibling().?.next_sibling != at) return error.WrongSibling;
        try write(at, out);
        try out.append(testing.allocator, if (at.next_sibling != null) ' ' else ']');
    }
    if (node.lastChild().?.next_sibling != null) return error.WrongLastChild;
}

fn writeName(node: *NodeBase, out: *std.ArrayList(u8)) !void {
    var name = try interfaces.Node.get_nodeName(node.instance());
    defer name.deinit(testing.allocator);
    try out.appendSlice(testing.allocator, name.asSlice());
}

fn expectCopy(source: Node, copy: Node, document: Node, whole: bool) !void {
    try testing.expect(copy != source and base(copy).parent_node == null and base(copy).next_sibling == null);
    var of: std.ArrayList(u8) = .empty;
    defer of.deinit(testing.allocator);
    var is: std.ArrayList(u8) = .empty;
    defer is.deinit(testing.allocator);
    if (whole) try write(base(source), &of) else try writeName(base(source), &of);
    try write(base(copy), &is);
    try testing.expectEqualStrings(of.items, is.items);
    var at: ?*NodeBase = base(copy);
    while (at) |node| : (at = dom.refcount.nextInTree(base(copy), node)) try testing.expect(node.documentInstance() == document);
}

/// Every tree of `nodes` nodes, a root's children at depth 1: `depths` holds the depth of each in tree order, where one is at
/// most a level below the one before it.
fn nextShape(depths: []u8) bool {
    var i = depths.len;
    while (i > 1) {
        i -= 1;
        const most = depths[i - 1] + 1;
        if (depths[i] < most) {
            depths[i] += 1;
            for (depths[i + 1 ..]) |*later| later.* = 1;
            return true;
        }
    }
    return false;
}

test "every tree of up to seven nodes is copied as it is, and nothing beside it" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const other = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    var shapes: usize = 0;
    var depths: [6]u8 = @splat(1);
    for (0..depths.len + 1) |size| {
        depths = @splat(1);
        while (true) {
            // What the source is among: a clone that went on past it would take the last.
            const around = try nodes.element(document, "div");
            const source = try nodes.element(document, "section");
            try nodes.append(around, try nodes.element(document, "i"));
            try nodes.append(around, source);
            try nodes.append(around, try nodes.element(document, "b"));
            var parents: [depths.len + 1]Node = undefined;
            parents[0] = source;
            for (depths[0..size], 0..) |depth, i| {
                const leaf = i + 1 == size or depths[i + 1] <= depth;
                const node = if (!leaf) try nodes.element(document, "p") else switch (i % 3) {
                    0 => try nodes.text(document, "text"),
                    1 => try nodes.comment(document, "comment"),
                    else => try nodes.element(document, "span"),
                };
                try nodes.append(parents[depth - 1], node);
                if (!leaf) parents[depth] = node;
            }
            for ([_]Node{ document, other }) |to| {
                const copy = try plain(source, to, true, null);
                try expectCopy(source, copy, to, true);
                const alone = try plain(source, to, false, null);
                try expectCopy(source, alone, to, false);
                dom.node_creation.destroyUninserted(copy);
                dom.node_creation.destroyUninserted(alone);
            }
            dom.node_creation.destroyUninserted(around);
            shapes += 1;
            if (size < 2 or !nextShape(depths[0..size])) break;
        }
    }
    // The Catalan numbers of 0 to 6.
    try testing.expectEqual(@as(usize, 1 + 1 + 2 + 5 + 14 + 42 + 132), shapes);
}

const Reads = struct {
    counts: dom.work_counts.Counts = .{},
    seen: u64 = 0,

    /// Whether a clone read its documents since the last question.
    fn since(self: *Reads) bool {
        defer self.seen = self.counts.clone_documents;
        return self.counts.clone_documents != self.seen;
    }
};

test "what a clone reads of its documents is kept for the next, and read again when one of them is another or says something else" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const other = try nodes.document();
    const source = try nodes.element(document, "p");
    defer dom.node_creation.destroyUninserted(source);
    try nodes.append(source, try nodes.element(document, "b"));

    var reads: Reads = .{};
    const counting = dom.work_counts.overrideForTest(&reads.counts);
    defer counting.restore();
    const check = struct {
        fn clone(node: Node, to: Node, fallback: ?Node, registry: ?Node) !void {
            const copy = try plain(node, to, true, fallback);
            defer dom.node_creation.destroyUninserted(copy);
            try expectCopy(node, copy, to, true);
            var at: ?*NodeBase = base(copy);
            while (at) |one| : (at = dom.refcount.nextInTree(base(copy), one))
                try testing.expectEqual(registry, try interfaces.Element.get_customElementRegistry(one.instance()));
        }
    }.clone;

    try check(source, document, null, null);
    try testing.expect(reads.since());
    for (0..5) |_| try check(source, document, null, null);
    try testing.expect(!reads.since());

    // Another document for the copies, and back.
    try check(source, other, null, null);
    try testing.expect(reads.since());
    try check(source, other, null, null);
    try testing.expect(!reads.since());

    // The document's registry, which comes with script's first look at it: a copy for that document has it by then, and one of
    // a source that had none has the fallback.
    const registry = try custom_elements.ensureGlobalRegistry(other);
    try check(source, other, null, null);
    try testing.expect(reads.since());
    try check(source, other, registry, registry);
    try testing.expect(reads.since());
    try check(source, other, registry, registry);
    try testing.expect(!reads.since());
    const named = try nodes.element(other, "p");
    defer dom.node_creation.destroyUninserted(named);
    try testing.expectEqual(@as(?Node, registry), try interfaces.Element.get_customElementRegistry(named));
    try check(named, other, null, registry);
    try testing.expect(reads.since());
    // To the document that has none.
    try check(named, document, null, null);
    try testing.expect(reads.since());

    // Something the sources' document sees for the first time: an attribute that the copies bring to the other document.
    try check(source, other, null, null);
    _ = reads.since();
    try testing.expect(!dom.heading_offsets.seen(base(other)));
    try nodes.setAttribute(source, "headingoffset", "1");
    try check(source, other, null, null);
    try testing.expect(reads.since());
    try testing.expect(dom.heading_offsets.seen(base(other)));
    try check(source, other, null, null);
    // The other document said that for the first time.
    _ = reads.since();
    try check(source, other, null, null);
    try testing.expect(!reads.since());
}

test "a clone after one that failed, and after one of a document that is gone, reads its own" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const source = try nodes.element(document, "p");
    defer dom.node_creation.destroyUninserted(source);
    try nodes.append(source, try nodes.text(document, "text"));
    for (0..3) |_| {
        const gone = try interfaces.Document.init(testing.allocator, &nodes.ctx);
        // An element's name is read in capitals where its document is an HTML document, as the source's is.
        try dom.document_internals.setDocumentType(gone, .html);
        const copy = try plain(source, gone, true, null);
        try expectCopy(source, copy, gone, true);
        dom.node_creation.destroyUninserted(copy);
        interfaces.Document.deinit(gone);
    }
    // One that nobody may copy so: a template's copy has contents of its own.
    const template = try nodes.element(document, "template");
    defer dom.node_creation.destroyUninserted(template);
    try testing.expectError(error.AskGeneric, dom.node_creation.clonePlain(base(template), document, true, null));
    const copy = try plain(source, document, true, null);
    defer dom.node_creation.destroyUninserted(copy);
    try expectCopy(source, copy, document, true);
}
