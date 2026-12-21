//! ins653 round 2, D4 (GitHub #653, [ruling ins653-7]): "clone a node" step 4 appends a copy to a
//! parent this clone made through mutation.appendClonedChild - every step of "insert" but the
//! three that cannot act on two nodes no script has seen and no tree holds (pre-insert validity,
//! adopt, the tree mutation record) - and a parent the caller gave (a template copy's contents, a
//! selectedcontent's fragment) through the full append.
//!
//! - A deep clone's every copied descendant goes through the clone's own append (the counter
//!   `mutation.overrideClonedAppendsForTest` reads), and the copy is the source's tree: names,
//!   data, node document.
//! - A document's clone: its children are copied into the copy, which is their node document.
//! - A template's clone: the contents' children are appended to the copy's contents (a parent the
//!   template's cloning steps give) by the full append, their descendants by the clone's own; all
//!   of them are in the template contents owner document.
//! - A clonable shadow root's copy gets its children by the clone's own append, and its slot is
//!   assigned the host copy's child.
//! - A shallow clone appends nothing.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");

const Node = *runtime.Instance;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const deep: webidl.Opt(bool) = .{ .was_passed = true, .value = true };
const shallow: webidl.Opt(bool) = .{ .was_passed = true, .value = false };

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

fn localName(node: Node) []const u8 {
    return (dom.node_creation.elementNames(node) orelse return "#non-element").local_name;
}

fn firstChild(node: Node) !Node {
    return (try interfaces.Node.get_firstChild(node)) orelse error.TestExpectedChild;
}

fn nextSibling(node: Node) !Node {
    return (try interfaces.Node.get_nextSibling(node)) orelse error.TestExpectedSibling;
}

fn ownerDocument(node: Node) !?Node {
    return interfaces.Node.get_ownerDocument(node);
}

/// The copy has the source's shape: the same names and Text data, child for child.
fn expectSameTree(source: Node, copy: Node) !void {
    try testing.expect(source != copy);
    try testing.expectEqualStrings(localName(source), localName(copy));
    var source_child = try interfaces.Node.get_firstChild(source);
    var copy_child = try interfaces.Node.get_firstChild(copy);
    while (source_child) |s| {
        const c = copy_child orelse return error.TestCopyMissesAChild;
        if (s.stateAs(interfaces.Text.State) != null) {
            var a = try interfaces.CharacterData.get_data(s);
            defer a.deinit(s.ctx.allocator);
            var b = try interfaces.CharacterData.get_data(c);
            defer b.deinit(c.ctx.allocator);
            try testing.expectEqualStrings(a.asSlice(), b.asSlice());
        } else try expectSameTree(s, c);
        source_child = try interfaces.Node.get_nextSibling(s);
        copy_child = try interfaces.Node.get_nextSibling(c);
    }
    try testing.expect(copy_child == null);
}

test "a deep clone appends every copied descendant through the clone's own append" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // <div><span><b></b></span>text<p></p></div>, detached and connected.
    const div = try page.element("div");
    const span = try page.add(div, "span");
    _ = try page.add(span, "b");
    _ = try interfaces.Node.call_appendChild(div, try page.text("text"));
    _ = try page.add(div, "p");

    var appends: u64 = 0;
    const counting = dom.mutation.overrideClonedAppendsForTest(&appends);
    defer counting.restore();

    const detached_copy = try interfaces.Node.call_cloneNode(div, deep);
    // span, b, the Text and p: the root has no parent to append to.
    try testing.expectEqual(@as(u64, 4), appends);
    try expectSameTree(div, detached_copy);
    try testing.expect((try ownerDocument(try firstChild(try firstChild(detached_copy)))) == page.document);

    _ = try interfaces.Node.call_appendChild(page.html, div);
    const connected_copy = try interfaces.Node.call_cloneNode(div, deep);
    try testing.expectEqual(@as(u64, 8), appends);
    try expectSameTree(div, connected_copy);
    try testing.expect(!try interfaces.Node.get_isConnected(connected_copy));

    // A shallow clone appends nothing.
    const leaf = try interfaces.Node.call_cloneNode(div, shallow);
    try testing.expectEqual(@as(u64, 8), appends);
    try testing.expect((try interfaces.Node.get_firstChild(leaf)) == null);

    _ = try interfaces.Node.call_appendChild(page.html, detached_copy);
    _ = try interfaces.Node.call_appendChild(page.html, connected_copy);
    _ = try interfaces.Node.call_appendChild(page.html, leaf);
}

test "a document's clone copies its children into the copy, their node document" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    _ = try page.add(page.html, "head");
    const body = try page.add(page.html, "body");
    _ = try interfaces.Node.call_appendChild(body, try page.text("hello"));

    var appends: u64 = 0;
    const counting = dom.mutation.overrideClonedAppendsForTest(&appends);
    defer counting.restore();

    const copy = try interfaces.Node.call_cloneNode(page.document, deep);
    defer interfaces.Document.deinit(copy);
    // html, head, body and the Text.
    try testing.expectEqual(@as(u64, 4), appends);
    const html_copy = try firstChild(copy);
    try expectSameTree(page.html, html_copy);
    // A document's children are made in the copy, and connected in it.
    const text_copy = try firstChild(try nextSibling(try firstChild(html_copy)));
    try testing.expect((try ownerDocument(text_copy)) == copy);
    try testing.expect(try interfaces.Node.get_isConnected(text_copy));
}

test "a template's clone appends the contents' children by the full append, their descendants by the clone's own" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const template = try page.add(page.html, "template");
    const content = try interfaces.HTMLTemplateElement.get_content(template);
    const contents_owner = (try ownerDocument(content)).?;
    try testing.expect(contents_owner != page.document);
    // The contents: <div><span></span>x</div><p></p>.
    const div = try interfaces.Document.call_createElement(contents_owner, str("div"), .notPassed());
    _ = try interfaces.Node.call_appendChild(content, div);
    _ = try interfaces.Node.call_appendChild(div, try interfaces.Document.call_createElement(contents_owner, str("span"), .notPassed()));
    _ = try interfaces.Node.call_appendChild(div, try interfaces.Document.call_createTextNode(contents_owner, str("x")));
    _ = try interfaces.Node.call_appendChild(content, try interfaces.Document.call_createElement(contents_owner, str("p"), .notPassed()));

    var appends: u64 = 0;
    const counting = dom.mutation.overrideClonedAppendsForTest(&appends);
    defer counting.restore();

    const copy = try interfaces.Node.call_cloneNode(template, deep);
    // div and p go to the copy's contents (a parent the template's cloning steps give: the full
    // append); span and the Text to the div's copy (the clone's own).
    try testing.expectEqual(@as(u64, 2), appends);
    const copy_content = try interfaces.HTMLTemplateElement.get_content(copy);
    try testing.expect(copy_content != content);
    const div_copy = try firstChild(copy_content);
    try expectSameTree(div, div_copy);
    try testing.expectEqualStrings("p", localName(try nextSibling(div_copy)));
    const copy_owner = (try ownerDocument(copy_content)).?;
    try testing.expect((try ownerDocument(div_copy)) == copy_owner);
    try testing.expect((try ownerDocument(try firstChild(div_copy))) == copy_owner);
    try testing.expect(copy_owner != page.document);
    _ = try interfaces.Node.call_appendChild(page.html, copy);
}

test "a clonable shadow root's copy gets its children through the clone's own append, and assigns its slot" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const host = try page.add(page.html, "div");
    const light = try page.add(host, "span");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_, .clonable = true });
    const wrapper = try page.element("section");
    _ = try interfaces.Node.call_appendChild(shadow, wrapper);
    const slot = try page.add(wrapper, "slot");
    try testing.expect((try interfaces.Slottable.get_assignedSlot(light)) == slot);

    var appends: u64 = 0;
    const counting = dom.mutation.overrideClonedAppendsForTest(&appends);
    defer counting.restore();

    const copy = try interfaces.Node.call_cloneNode(host, deep);
    // The light span, then the shadow copy's section and its slot.
    try testing.expectEqual(@as(u64, 3), appends);
    const shadow_copy = (try interfaces.Element.get_shadowRoot(copy)) orelse return error.TestExpectedShadowCopy;
    try testing.expect(shadow_copy != shadow);
    const slot_copy = try firstChild(try firstChild(shadow_copy));
    try testing.expectEqualStrings("slot", localName(slot_copy));
    try testing.expect((try interfaces.Slottable.get_assignedSlot(try firstChild(copy))) == slot_copy);
    try testing.expect((try ownerDocument(slot_copy)) == page.document);
    _ = try interfaces.Node.call_appendChild(page.html, copy);
}
