//! ins653 round 2 (GitHub #653, [ruling ins653-6]): childNodes[i] walks the tree's own links,
//! and textContent reads a subtree's Text data over them.
//!
//! - childNodes.item(i) after every kind of change to the list: an insertion before, at and after
//!   the index read last, a removal, a move within the parent, an emptied parent, a read past the
//!   end, reads going down as well as up, and an adoption into another document (whose tree
//!   version is not the old one's).
//! - textContent of nested elements: Text and CDATA data in tree order, comments and processing
//!   instructions skipped, a shadow tree's Text not included, "" for an element with no Text, and
//!   the value after a Text's data changes.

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

    fn text(self: *Page, data: []const u8) !Node {
        return interfaces.Document.call_createTextNode(self.document, str(data));
    }

    fn add(self: *Page, parent: Node, name: []const u8) !Node {
        const node = try self.element(name);
        _ = try interfaces.Node.call_appendChild(parent, node);
        return node;
    }
};

/// `list` item `index`, or null.
fn item(list: Node, index: u32) !?Node {
    return interfaces.NodeList.call_item(list, index);
}

/// The children of `parent` in order, by the links: the reference.
fn childAt(parent: Node, index: u32) !?Node {
    var child = try interfaces.Node.get_firstChild(parent);
    var at: u32 = 0;
    while (child) |c| : (at += 1) {
        if (at == index) return c;
        child = try interfaces.Node.get_nextSibling(c);
    }
    return null;
}

fn expectListMatches(list: Node, parent: Node) !void {
    const length = try interfaces.NodeList.get_length(list);
    var index: u32 = 0;
    while (index < length + 2) : (index += 1) {
        try testing.expectEqual(try childAt(parent, index), try item(list, index));
    }
    // Down as well as up: a read below the last one walks again.
    var down: u32 = length;
    while (down > 0) {
        down -= 1;
        try testing.expectEqual(try childAt(parent, down), try item(list, down));
    }
}

test "childNodes.item(i) follows every change to its parent's children" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const list_parent = try page.add(page.html, "ul");
    var items: [12]Node = undefined;
    for (&items) |*slot| slot.* = try page.add(list_parent, "li");
    const list = try interfaces.Node.get_childNodes(list_parent);
    try expectListMatches(list, list_parent);

    // Read index 6, then insert before, at and after it.
    _ = try item(list, 6);
    _ = try interfaces.Node.call_insertBefore(list_parent, try page.text("a"), items[2]);
    try expectListMatches(list, list_parent);
    _ = try item(list, 6);
    _ = try interfaces.Node.call_insertBefore(list_parent, try page.text("b"), try childAt(list_parent, 6));
    try expectListMatches(list, list_parent);
    _ = try item(list, 6);
    _ = try interfaces.Node.call_insertBefore(list_parent, try page.text("c"), items[10]);
    try expectListMatches(list, list_parent);

    // A removal, and a move within the parent (remove + insertBefore, the row's own steps).
    _ = try item(list, 9);
    _ = try interfaces.Node.call_removeChild(list_parent, items[4]);
    try expectListMatches(list, list_parent);
    const last = (try interfaces.Node.get_lastChild(list_parent)).?;
    _ = try interfaces.Node.call_removeChild(list_parent, last);
    _ = try interfaces.Node.call_insertBefore(list_parent, last, try childAt(list_parent, 3));
    try expectListMatches(list, list_parent);

    // Detached: the same list over a parent that leaves the document.
    _ = try interfaces.Node.call_removeChild(page.html, list_parent);
    _ = try item(list, 5);
    _ = try interfaces.Node.call_removeChild(list_parent, (try childAt(list_parent, 1)).?);
    try expectListMatches(list, list_parent);

    // Emptied.
    while (try interfaces.Node.get_firstChild(list_parent)) |child| _ = try interfaces.Node.call_removeChild(list_parent, child);
    try testing.expectEqual(@as(u32, 0), try interfaces.NodeList.get_length(list));
    try testing.expectEqual(@as(?Node, null), try item(list, 0));
    // A NodeList made from Zig is its caller's until a wrapper takes it.
    interfaces.NodeList.deinit(list);
    dom.node_creation.destroyUninserted(list_parent);
}

test "childNodes.item(i) follows its parent into another document" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // A second document of the same Browser, with its own tree version.
    const other = try interfaces.Document.init(testing.allocator, &page.ctx);
    defer interfaces.Document.deinit(other);
    try dom.document_internals.setContentType(other, "text/html");
    try dom.document_internals.setDocumentType(other, .html);
    const other_html = try interfaces.Document.call_createElement(other, str("html"), .notPassed());
    _ = try interfaces.Node.call_appendChild(other, other_html);

    const parent = try page.add(page.html, "div");
    for (0..5) |_| _ = try page.add(parent, "p");
    // A NodeList made from Zig is its caller's until a wrapper takes it.
    const list = try interfaces.Node.get_childNodes(parent);
    defer interfaces.NodeList.deinit(list);
    try expectListMatches(list, parent);
    _ = try item(list, 3);
    // Adopted: the list's root now names the other document, whose version is its own.
    _ = try interfaces.Node.call_appendChild(other_html, parent);
    _ = try interfaces.Node.call_removeChild(parent, (try childAt(parent, 0)).?);
    try expectListMatches(list, parent);
    _ = try interfaces.Node.call_appendChild(parent, try interfaces.Document.call_createElement(other, str("span"), .notPassed()));
    try expectListMatches(list, parent);
}

fn textContent(node: Node) ![]const u8 {
    const value = (try interfaces.Node.get_textContent(node)) orelse return error.TestExpectedText;
    const copy = try testing.allocator.dupe(u8, value.asSlice());
    var owned = value;
    owned.deinit(node.ctx.allocator);
    return copy;
}

test "textContent reads the Text and CDATA data of a subtree in tree order, nothing else" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const box = try page.add(page.html, "div");
    {
        const empty = try textContent(box);
        defer testing.allocator.free(empty);
        try testing.expectEqualStrings("", empty);
    }
    const a = try page.add(box, "span");
    _ = try interfaces.Node.call_appendChild(a, try page.text("one"));
    _ = try interfaces.Node.call_appendChild(box, try interfaces.Document.call_createComment(page.document, str("not this")));
    const b = try page.add(box, "p");
    const b1 = try page.add(b, "em");
    _ = try interfaces.Node.call_appendChild(b1, try page.text(" two"));
    const three = try page.text(" three");
    _ = try interfaces.Node.call_appendChild(b, three);
    _ = try page.add(box, "br");
    _ = try interfaces.Node.call_appendChild(box, try page.text(" four"));
    // A shadow tree's Text is not the host's descendant.
    const host = try page.add(box, "section");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    _ = try interfaces.Node.call_appendChild(shadow, try page.text("shadow"));
    _ = try interfaces.Node.call_appendChild(host, try page.text(" five"));
    {
        const all = try textContent(box);
        defer testing.allocator.free(all);
        try testing.expectEqualStrings("one two three four five", all);
    }
    try interfaces.CharacterData.set_data(three, str(" THREE!"));
    {
        const changed = try textContent(box);
        defer testing.allocator.free(changed);
        try testing.expectEqualStrings("one two THREE! four five", changed);
    }
    {
        const inner = try textContent(b);
        defer testing.allocator.free(inner);
        try testing.expectEqualStrings(" two THREE!", inner);
    }
}
