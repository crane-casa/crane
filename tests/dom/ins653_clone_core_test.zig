//! ins653 round 4 (GitHub #758, [ruling ins653-35], [ruling ins653-36]): "clone a node" makes a
//! copy from its source - the source's interface, name record, custom element state, registry,
//! node document and attribute list - with no walk of "create an element", links it with one write
//! per link, runs a parent's children changed steps once for all the children the clone gave it,
//! and does not recurse.
//!
//! - A tree of plain elements and text cloned in its own document creates no element through
//!   "create an element" (`custom_elements.create`), and each copy is what "create an element"
//!   would have made. Red before: one create per element.
//! - A name a custom element definition can take, and an element with a scoped registry, keep "create
//!   an element"; the custom names in tree order, which is the order their upgrades are enqueued in.
//! - A source in a template's contents, whose document is inert, and one in a document with no
//!   browsing context: copied in their own document, with that document's registry.
//! - A copy into another document (importNode, which a page takes a template's contents with) is made
//!   from its source too, with the new document's registry, or the fallback one. Red before: one
//!   create per element.
//! - Children changed: once per parent. Red before: once per child. Each kind that declares such
//!   steps has the result that a build with one insertion per child has.
//! - A tree deeper than the stack is long is cloned. Red before: the stack overflows.
//! - An allocation that fails anywhere in a clone of five nodes leaves the node count, the DOM
//!   memory figure and the document's counts as they were.
//! - The attribute change steps of a copied attribute run once for a name that has some, and are not
//!   called for one that has none.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");
const small_stack = @import("small_stack.zig");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const custom_elements = dom.custom_elements;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const deep: webidl.Opt(bool) = .{ .was_passed = true, .value = true };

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
        return elementOf(self.document, name);
    }

    fn add(self: *Page, parent: Node, name: []const u8) !Node {
        const node = try self.element(name);
        _ = try interfaces.Node.call_appendChild(parent, node);
        return node;
    }

    fn addText(self: *Page, parent: Node, data: []const u8) !void {
        _ = try interfaces.Node.call_appendChild(parent, try interfaces.Document.call_createTextNode(self.document, str(data)));
    }

    /// A list item as a page has it: <li class="item" id="..."><a href="/x">text</a>text</li> and a
    /// comment, detached.
    fn item(self: *Page) !Node {
        const li = try self.element("li");
        try interfaces.Element.call_setAttribute(li, str("class"), .{ .domstring = str("item") });
        try interfaces.Element.call_setAttribute(li, str("data-key"), .{ .domstring = str("7") });
        const a = try self.add(li, "a");
        try interfaces.Element.call_setAttribute(a, str("href"), .{ .domstring = str("/x") });
        try self.addText(a, "short");
        try self.addText(li, "a text longer than the node's own word");
        _ = try interfaces.Node.call_appendChild(li, try interfaces.Document.call_createComment(self.document, str("a comment longer than a word")));
        return li;
    }
};

fn elementOf(document: Node, name: []const u8) !Node {
    return interfaces.Document.call_createElement(document, str(name), .notPassed());
}

fn clone(node: Node) !Node {
    return interfaces.Node.call_cloneNode(node, deep);
}

fn drop(node: Node) void {
    dom.node_creation.destroyUninserted(node);
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

/// The next node of `root`'s tree in tree order.
fn nextIn(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |first| return first;
    var at = node;
    while (at != root) {
        if (at.next_sibling) |next| return next;
        at = at.parent_node.?;
    }
    return null;
}

/// Each node of `copy`'s tree is what "clone a single node" makes of `source`'s node there: the same
/// interface, name, custom element state, attributes or data, and node document `document`.
/// Without recursion: a source may be 100,000 deep.
fn expectSameTree(source: Node, copy: Node, document: Node) !void {
    var from: ?*NodeBase = base(source);
    var to: ?*NodeBase = base(copy);
    while (from) |s| {
        const c = to orelse return error.TestCopyMissesANode;
        try testing.expect(s != c);
        try testing.expectEqual(s.node_type, c.node_type);
        try testing.expectEqual(s.instance().vtable, c.instance().vtable);
        try testing.expect(c.documentInstance() == document and c.documentIsLive());
        try testing.expect(!c.rc_flags.creator or c == base(copy));
        try testing.expect(!c.is_connected);
        if (s.node_type == NodeBase.ELEMENT_NODE) {
            const s_view = dom.element_data.of(s.instance()).?;
            const c_view = dom.element_data.of(c.instance()).?;
            try testing.expectEqual(s_view.name, c_view.name);
            try testing.expectEqual(s_view.getAttributeCount(), c_view.getAttributeCount());
            for (0..s_view.getAttributeCount()) |i| {
                const a = s_view.attributeAt(i).?;
                const b = c_view.attributeAt(i).?;
                try testing.expectEqualStrings(a.local_name, b.local_name);
                try testing.expectEqualStrings(a.value, b.value);
            }
            try testing.expectEqual(s.element.customElementState(), c.element.customElementState());
        } else if (s.child_facts.leaf) {
            try testing.expectEqualStrings(dom.character_data.dataOf(s.instance()).?, dom.character_data.dataOf(c.instance()).?);
            try testing.expectEqual(dom.character_data.Data.ofLeaf(s).getLength(), dom.character_data.Data.ofLeaf(c).getLength());
        }
        from = nextIn(s, base(source));
        to = nextIn(c, base(copy));
    }
    try testing.expect(to == null);
}

/// The installed custom element steps with a count on "create an element".
const Creates = struct {
    var count: usize = 0;
    var names: [16][]const u8 = undefined;
    var under: @TypeOf(custom_elements.installedForTest()) = .{};

    fn create(options: custom_elements.Creation) anyerror!Node {
        if (count < names.len) names[count] = options.local_name;
        count += 1;
        return under.owner.?.create(options);
    }

    fn install() @TypeOf(custom_elements.overrideForTest(.{})) {
        under = custom_elements.installedForTest();
        var counted = under;
        counted.owner.?.create = &create;
        count = 0;
        return custom_elements.overrideForTest(counted);
    }
};

test "a tree of plain elements is cloned in its document with no element created through create-an-element" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const root = try page.element("ul");
    defer drop(root);
    for (0..4) |_| _ = try interfaces.Node.call_appendChild(root, try page.item());
    // Kinds of every shape: an unknown name, SVG and MathML, a control, a table's parts.
    for ([_][]const u8{ "blink", "notahtmlname", "button", "table", "h2", "select", "label", "output" }) |name| _ = try page.add(root, name);
    const svg_uri = str("http://www.w3.org/2000/svg");
    const svg = try interfaces.Document.call_createElementNS(page.document, svg_uri, str("svg"), .notPassed());
    _ = try interfaces.Node.call_appendChild(root, svg);
    _ = try interfaces.Node.call_appendChild(svg, try interfaces.Document.call_createElementNS(page.document, svg_uri, str("path"), .notPassed()));
    const math = try interfaces.Document.call_createElementNS(page.document, str("http://www.w3.org/1998/Math/MathML"), str("math"), .notPassed());
    _ = try interfaces.Node.call_appendChild(root, math);

    const counting = Creates.install();
    defer counting.restore();
    const copy = try clone(root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(root, copy, page.document);
    try testing.expectEqual(try interfaces.Element.get_customElementRegistry(root), try interfaces.Element.get_customElementRegistry(copy));

    // The copy is a tree of its own: a write to it leaves the source alone.
    const li = (try interfaces.Node.get_firstChild(copy)).?;
    try interfaces.Element.call_setAttribute(li, str("class"), .{ .domstring = str("other") });
    const li_source = (try interfaces.Node.get_firstChild(root)).?;
    try testing.expectEqualStrings("item", dom.element_data.of(li_source).?.classValue());
}

test "a slot is copied from its source, with a name of its own" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const root = try page.element("div");
    defer drop(root);
    const slot = try page.add(root, "slot");
    try interfaces.Element.call_setAttribute(slot, str("name"), .{ .domstring = str("a") });
    _ = try page.add(slot, "b");
    _ = try page.add(root, "slot");

    const counting = Creates.install();
    defer counting.restore();
    const copy = try clone(root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(root, copy, page.document);
    const first = (try interfaces.Node.get_firstChild(copy)).?;
    try testing.expectEqualStrings("a", slotName(first));
    try testing.expectEqualStrings("", slotName((try interfaces.Node.get_nextSibling(first)).?));
    try interfaces.Element.call_setAttribute(first, str("name"), .{ .domstring = str("b") });
    try testing.expectEqualStrings("b", slotName(first));
    try testing.expectEqualStrings("a", slotName(slot));
}

/// The name that a slot's state says.
fn slotName(slot: *runtime.Instance) []const u8 {
    const values = dom.attribute_values.tableOf(runtime.BrowserScope.ofInstance(slot));
    return dom.attribute_values.bytesIn(values, dom.slot_helpers.slotState(base(slot)).?.name);
}

test "a clone creates the elements a definition can name in tree order, and only those" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // <div><x-a><p><x-b></x-b><x-nobodys></x-nobodys></p></x-a><x-c></x-c></div>
    const root = try page.element("div");
    defer drop(root);
    const a = try page.add(root, "x-a");
    const p = try page.add(a, "p");
    _ = try page.add(p, "x-b");
    _ = try page.add(root, "x-c");
    // One that no registry has a definition of is copied from its source (GitHub #1104).
    _ = try page.add(p, "x-nobodys");
    for ([_][]const u8{ "x-a", "x-b", "x-c" }) |name| try dom.element_name.noteDefined(runtime.BrowserScope.ofInstance(root), name);

    const counting = Creates.install();
    defer counting.restore();
    const copy = try clone(root);
    defer drop(copy);
    // "Create an element" enqueues each upgrade, so this is their order (DOM "clone a node" is
    // tree order: a node's copy before its children's, its children's before its next sibling's).
    try testing.expectEqual(@as(usize, 3), Creates.count);
    for ([_][]const u8{ "x-a", "x-b", "x-c" }, Creates.names[0..3]) |expected, name| try testing.expectEqualStrings(expected, name);
    try expectSameTree(root, copy, page.document);
}

/// `document.importNode(node, true)`.
fn import(document: Node, node: Node) !Node {
    return interfaces.Document.call_importNode(document, node, .{ .was_passed = true, .value = .{ .boolean = true } });
}

/// Each element of `copy`'s tree has the custom element registry `registry`.
fn expectRegistry(registry: ?Node, copy: Node) !void {
    var at: ?*NodeBase = base(copy);
    while (at) |node| : (at = nextIn(node, base(copy))) {
        if (node.node_type == NodeBase.ELEMENT_NODE) try testing.expectEqual(registry, try interfaces.Element.get_customElementRegistry(node.instance()));
    }
}

test "a copy into another document is made from its source, and is that document's" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const implementation = try interfaces.Document.get_implementation(page.document);
    defer runtime.Instance.deinit(implementation);
    const other = try interfaces.DOMImplementation.call_createHTMLDocument(implementation, .notPassed());
    defer interfaces.Document.deinit(other);
    const root = try page.item();
    defer drop(root);

    const counting = Creates.install();
    defer counting.restore();
    const copy = try import(other, root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(root, copy, other);
    try expectRegistry(null, copy);
    // And back. The attribute list is one for the three: a write to one of them is its own.
    const back = try import(page.document, copy);
    defer drop(back);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(root, back, page.document);
    try interfaces.Element.call_setAttribute(back, str("class"), .{ .domstring = str("back") });
    try testing.expectEqualStrings("item", dom.element_data.of(copy).?.classValue());
    try testing.expectEqualStrings("item", dom.element_data.of(root).?.classValue());
    // A node with nothing under it, and one of the two that an import takes alone.
    const alone = try interfaces.Document.call_importNode(other, root, .notPassed());
    defer drop(alone);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try testing.expect((try interfaces.Node.get_firstChild(alone)) == null);
    try testing.expect(base(alone).documentInstance() == other);
}

test "a copy's registry is the new document's, whichever of the two documents has one" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const global = try custom_elements.ensureGlobalRegistry(page.document);
    const implementation = try interfaces.Document.get_implementation(page.document);
    defer runtime.Instance.deinit(implementation);
    const other = try interfaces.DOMImplementation.call_createHTMLDocument(implementation, .notPassed());
    defer interfaces.Document.deinit(other);
    const named = try page.item();
    defer drop(named);
    try expectRegistry(global, named);
    const bare = try elementOf(other, "section");
    defer drop(bare);
    _ = try interfaces.Node.call_appendChild(bare, try elementOf(other, "p"));
    try expectRegistry(null, bare);

    const counting = Creates.install();
    defer counting.restore();
    // "Clone a single node" step 2.3: a global registry becomes the new document's, which has none.
    const out = try import(other, named);
    defer drop(out);
    try expectRegistry(null, out);
    try expectSameTree(named, out, other);
    // Step 2.2: one that has none takes the fallback, importNode's own document's.
    const in = try import(page.document, bare);
    defer drop(in);
    try expectRegistry(global, in);
    try expectSameTree(bare, in, page.document);
    // cloneNode has no fallback.
    const same = try clone(bare);
    defer drop(same);
    try expectRegistry(null, same);
    try testing.expectEqual(@as(usize, 0), Creates.count);

    // A scoped fallback is for the elements that have none, and "create an element" gives it.
    const scoped = try interfaces.CustomElementRegistry.call_constructor(&page.ctx);
    defer runtime.Instance.deinit(scoped);
    const given = try interfaces.Document.call_importNode(page.document, bare, .{ .was_passed = true, .value = .{ .import_node_options = .{ .customElementRegistry = scoped } } });
    defer drop(given);
    try testing.expectEqual(@as(usize, 2), Creates.count);
    try expectRegistry(scoped, given);
    const kept = try interfaces.Document.call_importNode(page.document, named, .{ .was_passed = true, .value = .{ .import_node_options = .{ .customElementRegistry = scoped } } });
    defer drop(kept);
    try testing.expectEqual(@as(usize, 2), Creates.count);
    try expectRegistry(global, kept);
}

test "a copy that has a headingoffset attribute tells its new document" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const implementation = try interfaces.Document.get_implementation(page.document);
    defer runtime.Instance.deinit(implementation);
    const other = try interfaces.DOMImplementation.call_createHTMLDocument(implementation, .notPassed());
    defer interfaces.Document.deinit(other);
    const section = try elementOf(other, "section");
    defer drop(section);

    const before = try import(page.document, section);
    defer drop(before);
    try testing.expect(!dom.heading_offsets.seen(base(page.document)));
    try interfaces.Element.call_setAttribute(section, str("headingoffset"), .{ .domstring = str("1") });
    const copy = try import(page.document, section);
    defer drop(copy);
    try testing.expect(dom.heading_offsets.seen(base(page.document)));
}

test "a DocumentFragment is copied from its source, and a shadow root is not" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const makers = custom_elements.copyMakers().?;
    try testing.expect(makers.find(interfaces.DocumentFragment.vtable.interface_key) != null);
    try testing.expect(makers.find(interfaces.ShadowRoot.vtable.interface_key) == null);

    const fragment = try interfaces.Document.call_createDocumentFragment(page.document);
    defer drop(fragment);
    _ = try interfaces.Node.call_appendChild(fragment, try page.item());
    _ = try interfaces.Node.call_appendChild(fragment, try page.item());
    const copy = try clone(fragment);
    defer drop(copy);
    try expectSameTree(fragment, copy, page.document);
    const shallow = try interfaces.Node.call_cloneNode(fragment, .notPassed());
    defer drop(shallow);
    try testing.expect((try interfaces.Node.get_firstChild(shallow)) == null);
    try testing.expect(base(shallow).documentInstance() == page.document);
    // The copy of a template's contents is no template's.
    const template = try page.add(page.html, "template");
    const content = try interfaces.HTMLTemplateElement.get_content(template);
    try testing.expect(base(content).rc_flags.hosted);
    const plain = try clone(content);
    defer drop(plain);
    try testing.expect(!base(plain).rc_flags.hosted);
    try testing.expect(dom.template_contents.host(plain) == null);
}

test "a source in a document with no browsing context is copied in it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const implementation = try interfaces.Document.get_implementation(page.document);
    defer runtime.Instance.deinit(implementation);
    const other = try interfaces.DOMImplementation.call_createHTMLDocument(implementation, .notPassed());
    defer interfaces.Document.deinit(other);
    const root = try elementOf(other, "section");
    defer drop(root);
    const inner = try elementOf(other, "p");
    _ = try interfaces.Node.call_appendChild(root, inner);
    _ = try interfaces.Node.call_appendChild(inner, try interfaces.Document.call_createTextNode(other, str("text")));

    const counting = Creates.install();
    defer counting.restore();
    const copy = try clone(root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(root, copy, other);
    // The document's registry, null here, is the copy's.
    try testing.expectEqual(try interfaces.Document.get_customElementRegistry(other), try interfaces.Element.get_customElementRegistry(copy));
}

test "a template's contents are copied in their inert document" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const template = try page.add(page.html, "template");
    const content = try interfaces.HTMLTemplateElement.get_content(template);
    const inert = (try interfaces.Node.get_ownerDocument(content)).?;
    try testing.expect(inert != page.document);
    const row = try elementOf(inert, "tr");
    _ = try interfaces.Node.call_appendChild(content, row);
    const cell = try elementOf(inert, "td");
    _ = try interfaces.Node.call_appendChild(row, cell);
    _ = try interfaces.Node.call_appendChild(cell, try interfaces.Document.call_createTextNode(inert, str("cell")));

    const counting = Creates.install();
    defer counting.restore();
    // template.content.cloneNode(true): what a page does for each row.
    const copy = try clone(content);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(row, (try interfaces.Node.get_firstChild(copy)).?, inert);
    // The same contents imported into the page are made from their source too.
    const imported = try import(page.document, content);
    defer drop(imported);
    try testing.expectEqual(@as(usize, 0), Creates.count);
    try expectSameTree(row, (try interfaces.Node.get_firstChild(imported)).?, page.document);
    try testing.expect(base(imported).documentInstance() == page.document);
}

test "an element with a scoped registry is created with it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registry = try interfaces.CustomElementRegistry.call_constructor(&page.ctx);
    defer runtime.Instance.deinit(registry);
    const root = try page.element("div");
    defer drop(root);
    const scoped = try page.add(root, "span");
    try custom_elements.setElementRegistry(scoped, registry);
    _ = try page.add(root, "p");

    const counting = Creates.install();
    defer counting.restore();
    const copy = try clone(root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 1), Creates.count);
    const scoped_copy = (try interfaces.Node.get_firstChild(copy)).?;
    try testing.expectEqual(@as(?Node, registry), try interfaces.Element.get_customElementRegistry(scoped_copy));
    try testing.expectEqual(try interfaces.Element.get_customElementRegistry(root), try interfaces.Element.get_customElementRegistry(copy));
}

// ---------------------------------------------------------------------------------------------
// The children changed steps
// ---------------------------------------------------------------------------------------------

const Changed = struct {
    var count: usize = 0;
    fn step(_: *NodeBase, change: dom.node_steps.ChildrenChange) bool {
        if (change == .inserted) count += 1;
        return false;
    }
};

test "a parent's children changed steps run once for the children a clone gives it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // <ul> with three items (li: 3 children, a: 1) and one empty element.
    const root = try page.element("ul");
    defer drop(root);
    for (0..3) |_| _ = try interfaces.Node.call_appendChild(root, try page.item());
    _ = try page.add(root, "li");

    // The audit calls the steps the dispatch skipped, this one with them.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerChildrenChanged(.{ .run = &Changed.step, .filter = .{ .elements = true } });
    Changed.count = 0;
    const copy = try clone(root);
    defer drop(copy);
    // ul, three li, three a. One per child would be 4 + 3 * (3 + 1) = 16.
    try testing.expectEqual(@as(usize, 7), Changed.count);
}

/// The kinds that declare children changed steps ([ruling ins653-35], item 3), and what reads the
/// result of them.
const changed_kinds = .{ "textarea", "style", "title", "script" };
const changed_svg_kinds = .{ "style", "title", "script" };

test "each kind with children changed steps has, cloned, the result of one insertion per child" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const svg_uri = str("http://www.w3.org/2000/svg");
    inline for (changed_kinds ++ changed_svg_kinds, 0..) |name, i| {
        const svg = i >= changed_kinds.len;
        const source = if (svg)
            try interfaces.Document.call_createElementNS(page.document, svg_uri, str(name), .notPassed())
        else
            try page.element(name);
        defer drop(source);
        for ([_][]const u8{ "a {", " color: red ", "}" }) |part| try page.addText(source, part);
        const steps = dom.node_steps.ofInstance(source) orelse return error.TestKindDeclaresNoSteps;
        try testing.expect(steps.children_changed != null);

        const copy = try clone(source);
        defer drop(copy);
        try expectSameTree(source, copy, page.document);
        // The steps on the copy once more change nothing: all its insertions together did what
        // each alone would have done.
        const text = try interfaces.Node.get_textContent(copy);
        defer if (text) |t| {
            var owned = t;
            owned.deinit(copy.ctx.allocator);
        };
        try testing.expectEqualStrings("a { color: red }", text.?.asSlice());
        if (comptime std.mem.eql(u8, name, "textarea")) {
            var value = try interfaces.HTMLTextAreaElement.get_value(copy);
            defer value.deinit(copy.ctx.allocator);
            try testing.expectEqualStrings("a { color: red }", value.asSlice());
            try testing.expectEqual(@as(u32, 0), (try interfaces.HTMLTextAreaElement.get_selectionEnd(copy)));
        }
        if (comptime std.mem.eql(u8, name, "style")) {
            // Not connected: no style sheet, however many times the block was updated.
            const sheet = if (svg) try interfaces.SVGStyleElement.get_sheet(copy) else try interfaces.HTMLStyleElement.get_sheet(copy);
            try testing.expect(sheet == null);
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Depth
// ---------------------------------------------------------------------------------------------

fn deepTree() !void {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // A chain, its copy linked under its bottom, and again: 2^14 = 16,384 deep in 14 clones and 14
    // insertions, each of which walks what it links once.
    const root = try page.element("div");
    defer drop(root);
    var bottom = base(root);
    var depth: usize = 1;
    while (depth < small_stack.deep) : (depth *= 2) {
        const copy = try clone(root);
        _ = try interfaces.Node.call_appendChild(bottom.instance(), copy);
        while (bottom.firstChild()) |child| bottom = child;
    }
    try page.addText(bottom.instance(), "the bottom");
    const copy = try clone(root);
    defer drop(copy);
    try expectSameTree(root, copy, page.document);
}

test "a tree deeper than the stack is long is cloned" {
    try small_stack.on(deepTree);
}

// ---------------------------------------------------------------------------------------------
// Failures
// ---------------------------------------------------------------------------------------------

/// What a clone adds to and a failed one must leave as it was.
const Figures = struct {
    nodes: usize,
    memory: usize,
    referencing: u32,
    foreign_roots: u32,
    foreign_holds: u32,

    fn of(page: *Page) Figures {
        const counts = dom.refcount.documentCounts(page.document).?;
        return .{
            .nodes = dom.instance_bridge.entryCount(&page.scope),
            .memory = page.scope.dom_memory.held(),
            .referencing = counts.referencing_nodes,
            .foreign_roots = counts.foreign_roots,
            .foreign_holds = counts.foreign_holds,
        };
    }
};

test "an allocation that fails anywhere in a clone of five nodes leaves every figure as it was" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.close();
    // li, a, two Texts (one with a block of its own), a comment.
    const root = try page.item();
    defer drop(root);
    // Warm what the first clone makes once.
    drop(try clone(root));

    const before = Figures.of(&page);
    var failed: usize = 0;
    var copies: std.ArrayList(Node) = .empty;
    defer copies.deinit(testing.allocator);
    // Clones are kept, so the Browser's heap needs more from its allocator as they grow: every
    // allocation a clone can make fails here in turn.
    while (copies.items.len < 200) {
        const now = Figures.of(&page);
        var skip: usize = 0;
        const copy = while (true) : (skip += 1) {
            failing.fail_index = failing.alloc_index + skip;
            failing.resize_fail_index = failing.resize_index + skip;
            const made = clone(root);
            failing.fail_index = std.math.maxInt(usize);
            failing.resize_fail_index = std.math.maxInt(usize);
            if (made) |copy| break copy else |_| {
                failed += 1;
                try testing.expectEqual(now, Figures.of(&page));
            }
        };
        try expectSameTree(root, copy, page.document);
        const after = Figures.of(&page);
        try testing.expectEqual(now.nodes + 5, after.nodes);
        try testing.expectEqual(now.referencing + 5, after.referencing);
        try testing.expectEqual(now.foreign_roots + 1, after.foreign_roots);
        try testing.expectEqual(now.foreign_holds + 1, after.foreign_holds);
        try copies.append(testing.allocator, copy);
    }
    try testing.expect(failed > 0);
    for (copies.items) |copy| drop(copy);
    try testing.expectEqual(before, Figures.of(&page));
}

// ---------------------------------------------------------------------------------------------
// Attributes
// ---------------------------------------------------------------------------------------------

const AttributeCalls = struct {
    var count: usize = 0;
    var value_len: usize = 0;
    fn step(_: Node, _: []const u8, old_value: ?[]const u8, value: ?[]const u8, _: ?[]const u8) void {
        count += 1;
        if (old_value != null) value_len += 1000;
        if (value) |text| value_len += text.len;
    }
};

test "a copied attribute runs the steps its name has, once, with a null old value" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const override = dom.attribute_change_steps.overrideForTest();
    defer override.restore();
    dom.attribute_change_steps.installForAttribute("http://www.w3.org/1999/xhtml", "lang", .{ .change = &AttributeCalls.step });
    const root = try page.element("div");
    defer drop(root);
    try interfaces.Element.call_setAttribute(root, str("id"), .{ .domstring = str("one") });
    const child = try page.add(root, "p");
    try interfaces.Element.call_setAttribute(child, str("lang"), .{ .domstring = str("en-GB") });
    try interfaces.Element.call_setAttribute(child, str("title"), .{ .domstring = str("t") });

    AttributeCalls.count = 0;
    AttributeCalls.value_len = 0;
    const copy = try clone(root);
    defer drop(copy);
    try testing.expectEqual(@as(usize, 1), AttributeCalls.count);
    try testing.expectEqual(@as(usize, 5), AttributeCalls.value_len);
    try expectSameTree(root, copy, page.document);
}

test "a copy has the values Crane keeps beside an attribute: the inline style, the nonce, an event handler" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const root = try page.element("div");
    defer drop(root);
    try interfaces.Element.call_setAttribute(root, str("style"), .{ .domstring = str("color: red") });
    try interfaces.Element.call_setAttribute(root, str("nonce"), .{ .domstring = str("abc") });
    const copy = try clone(root);
    defer drop(copy);
    var nonce = try interfaces.HTMLElement.get_nonce(copy);
    defer nonce.deinit(copy.ctx.allocator);
    try testing.expectEqualStrings("abc", nonce.asSlice());
    const style = try interfaces.HTMLElement.get_style(copy);
    var css = try interfaces.CSSStyleDeclaration.get_cssText(style);
    defer css.deinit(copy.ctx.allocator);
    try testing.expectEqualStrings("color: red;", css.asSlice());
}
