//! Lane ins653 (GitHub #653): a node of another document that comes to one - given to `createDocument`, `appendChild`,
//! `insertBefore`, `replaceChild`, `append`, `before` or `document.body` - is adopted, and both documents' books say so: the
//! nodes that name each (dom.refcount.DocumentCounts.referencing_nodes), its detached trees and how many of them something
//! holds (foreign_roots, foreign_holds), and what its own tree says is held (NodeBase.subtree_holds).
//!
//! "Insert" and "remove" read the node document once, and the counts of the link and the unlink are taken from that one
//! (refcount.SharedDocument): so no node may be given another document while a parent of the old one still has it.
//! `createDocument` named a doctype its new document first and took it out of its old one after:
//! `createDocument(null, null, document.doctype)`, in WPT's dom/nodes/DOMImplementation-createDocument.html. The numbers
//! here are counted anew from the trees, not from what a step should have added.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");

const allocator = testing.allocator;
const refcount = dom.refcount;
const NodeBase = dom.NodeBase;

fn base(instance: *runtime.Instance) *NodeBase {
    return dom.instance_bridge.getNodeBase(instance).?;
}

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    ctx: runtime.ContextData,
    /// `from` has a doctype, <html>, <body> and in it a div with two spans; `to` the same but the div, which is a p.
    from: Tree,
    to: Tree,
    /// Every document and every node the test made: each is held.
    documents: std.ArrayList(*runtime.Instance) = .empty,
    nodes: std.ArrayList(*runtime.Instance) = .empty,

    const Tree = struct { document: *runtime.Instance, doctype: *runtime.Instance, html: *runtime.Instance, body: *runtime.Instance, child: *runtime.Instance };

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(allocator);
        self.* = .{ .ctx = try runtime.ContextData.init(allocator, .{}), .from = undefined, .to = undefined };
        self.from = try self.tree("div", 2);
        self.to = try self.tree("p", 0);
        try self.expectBooks();
    }

    fn deinit(self: *Page) void {
        // The trees that are in no document go first, each with its root.
        var roots: usize = 0;
        for (self.nodes.items) |node| if (base(node).parent_node == null) {
            self.nodes.items[roots] = node;
            roots += 1;
        };
        for (self.nodes.items[0..roots]) |root| dom.node_creation.destroyUninserted(root);
        for (self.documents.items) |document| interfaces.Document.deinit(document);
        self.nodes.deinit(allocator);
        self.documents.deinit(allocator);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn tree(self: *Page, name: []const u8, spans: usize) !Tree {
        const document = try interfaces.Document.init(allocator, &self.ctx);
        try self.documents.append(allocator, document);
        try dom.document_internals.setContentType(document, "text/html");
        try dom.document_internals.setDocumentType(document, .html);
        const made: Tree = .{ .document = document, .doctype = try self.newDoctype(document), .html = try self.element(document, "html"), .body = try self.element(document, "body"), .child = try self.element(document, name) };
        _ = try interfaces.Node.call_appendChild(document, made.doctype);
        _ = try interfaces.Node.call_appendChild(document, made.html);
        _ = try interfaces.Node.call_appendChild(made.html, made.body);
        _ = try interfaces.Node.call_appendChild(made.body, made.child);
        for (0..spans) |_| _ = try interfaces.Node.call_appendChild(made.child, try self.element(document, "span"));
        return made;
    }

    /// The test keeps it: it takes over the reference the node was made with.
    fn kept(self: *Page, node: *runtime.Instance) !*runtime.Instance {
        _ = refcount.claimCreatorReference(base(node));
        try self.nodes.append(allocator, node);
        return node;
    }

    fn element(self: *Page, document: *runtime.Instance, name: []const u8) !*runtime.Instance {
        return self.kept(try interfaces.Document.call_createElement(document, str(name), .{ .was_passed = false, .value = undefined }));
    }

    fn implementationOf(document: *runtime.Instance) !*runtime.Instance {
        return interfaces.Document.get_implementation(document);
    }

    fn newDoctype(self: *Page, document: *runtime.Instance) !*runtime.Instance {
        const implementation = try implementationOf(document);
        defer runtime.Instance.deinit(implementation);
        return self.kept(try interfaces.DOMImplementation.call_createDocumentType(implementation, str("html"), str(""), str("")));
    }

    fn createDocument(self: *Page, implementation_of: *runtime.Instance, doctype: *runtime.Instance) !*runtime.Instance {
        const implementation = try implementationOf(implementation_of);
        defer runtime.Instance.deinit(implementation);
        const made = try interfaces.DOMImplementation.call_createDocument(implementation, null, str("root"), .{ .was_passed = true, .value = doctype });
        try self.documents.append(allocator, made);
        return made;
    }

    /// Every document's books, counted anew.
    fn expectBooks(self: *Page) !void {
        for (self.documents.items, 0..) |document, i| {
            errdefer std.log.err("document {d} of {d}", .{ i + 1, self.documents.items.len });
            var naming: u32 = 0;
            var roots: u32 = 0;
            var held: u32 = 0;
            for (self.documents.items) |other| naming += countNaming(base(other), document);
            for (self.nodes.items) |node| {
                const root = base(node);
                if (root.parent_node != null) continue;
                try refcount.verifyTree(root);
                naming += countNaming(root, document);
                if (root.documentInstance() != document) continue;
                roots += 1;
                // A tree that something holds counts once, however much of it is held.
                held += @intFromBool(root.subtree_holds != 0);
            }
            try refcount.verifyTree(base(document));
            const counts = refcount.documentCounts(document).?;
            try testing.expectEqual(naming, counts.referencing_nodes);
            try testing.expectEqual(roots, counts.foreign_roots);
            try testing.expectEqual(held, counts.foreign_holds);
        }
    }

    /// How many nodes of `root`'s tree, a Document not among them, name `document`.
    fn countNaming(root: *NodeBase, document: *runtime.Instance) u32 {
        var count: u32 = @intFromBool(root.node_type != NodeBase.DOCUMENT_NODE and root.documentInstance() == document);
        var child = root.firstChild();
        while (child) |at| : (child = at.next_sibling) count += countNaming(at, document);
        return count;
    }
};

test "a doctype given to createDocument leaves the document it is in, and both documents' counts follow" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const doctype = page.from.doctype;
    // Out of its document's tree into a new document, and out of that one into the next.
    for ([_]*runtime.Instance{ page.from.document, page.to.document }) |maker| {
        const made = try page.createDocument(maker, doctype);
        try testing.expectEqual(base(made), base(doctype).parent_node.?);
        try testing.expectEqual(made, base(doctype).documentInstance().?);
        try page.expectBooks();
    }
    try testing.expectEqual(base(page.from.html), base(page.from.document).firstChild().?);
    const last = try page.createDocument(page.documents.items[page.documents.items.len - 1], doctype);
    try testing.expectEqual(null, base(page.documents.items[page.documents.items.len - 2]).firstChild().?.previousSibling());
    try testing.expectEqual(base(last), base(doctype).parent_node.?);
    try page.expectBooks();
    // One that is in no tree yet, its own document's and another's.
    _ = try page.createDocument(page.from.document, try page.newDoctype(page.from.document));
    _ = try page.createDocument(page.from.document, try page.newDoctype(page.to.document));
    try page.expectBooks();
}

/// The members that put a node in a tree.
const Way = enum { append_child, insert_before, replace_child, append, before };

fn put(way: Way, node: *runtime.Instance, parent: *runtime.Instance, at: *runtime.Instance) !void {
    const nodes = [_]@typeInfo(@typeInfo(@TypeOf(interfaces.Element.call_append)).@"fn".param_types[1].?).pointer.child{.{ .node = node }};
    switch (way) {
        .append_child => _ = try interfaces.Node.call_appendChild(parent, node),
        .insert_before => _ = try interfaces.Node.call_insertBefore(parent, node, at),
        .replace_child => _ = try interfaces.Node.call_replaceChild(parent, node, at),
        .append => if (base(parent).node_type == NodeBase.DOCUMENT_NODE) try interfaces.Document.call_append(parent, &nodes) else try interfaces.Element.call_append(parent, &nodes),
        .before => try interfaces.Element.call_before(at, &nodes),
    }
}

test "an element of another document leaves it for the parent it is given to, and both documents' counts follow" {
    for (std.enums.values(Way)) |way| for ([_]bool{ true, false }) |in_its_document| {
        errdefer std.log.err("{s}, {s}", .{ @tagName(way), if (in_its_document) "in its document" else "in no tree" });
        var page: Page = undefined;
        try page.init();
        defer page.deinit();
        const node = page.from.child;
        if (!in_its_document) _ = try interfaces.Node.call_removeChild(page.from.body, node);
        try page.expectBooks();
        try put(way, node, page.to.body, page.to.child);
        try testing.expectEqual(base(page.to.body), base(node).parent_node.?);
        try testing.expectEqual(page.to.document, base(base(node).firstChild().?.registeredInstance().?).documentInstance().?);
        try page.expectBooks();
        // Its old parent goes to a third document, and then it is given back to that.
        const third = try page.createDocument(page.to.document, page.to.doctype);
        const root = base(third).lastChild().?.registeredInstance().?;
        try put(.append_child, page.from.body, root, root);
        try put(if (way == .append_child or way == .append) way else .append_child, node, page.from.body, page.from.body);
        try testing.expectEqual(third, base(node).documentInstance().?);
        try page.expectBooks();
    };
}

test "a doctype of another document leaves it for the document it is given to, and both documents' counts follow" {
    for (std.enums.values(Way)) |way| for ([_]bool{ true, false }) |in_its_document| {
        errdefer std.log.err("{s}, {s}", .{ @tagName(way), if (in_its_document) "in its document" else "in no tree" });
        var page: Page = undefined;
        try page.init();
        defer page.deinit();
        const doctype = page.from.doctype;
        if (!in_its_document) _ = try interfaces.Node.call_removeChild(page.from.document, doctype);
        // Where a doctype may come: there is no other, but the one it replaces, and no element before it.
        if (way != .replace_child) _ = try interfaces.Node.call_removeChild(page.to.document, page.to.doctype);
        if (way == .append_child or way == .append) _ = try interfaces.Node.call_removeChild(page.to.document, page.to.html);
        try page.expectBooks();
        try put(way, doctype, page.to.document, if (way == .replace_child) page.to.doctype else page.to.html);
        try testing.expectEqual(base(page.to.document), base(doctype).parent_node.?);
        try testing.expectEqual(page.to.document, base(doctype).documentInstance().?);
        try page.expectBooks();
    };
}

test "a body of another document that document.body is set to leaves it, and both documents' counts follow" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    try interfaces.Document.set_body(page.to.document, page.from.body);
    try testing.expectEqual(base(page.to.html), base(page.from.body).parent_node.?);
    try testing.expectEqual(page.to.document, base(page.from.child).documentInstance().?);
    try page.expectBooks();
}
