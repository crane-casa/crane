//! ins653 D20 (GitHub #653): "string replace all" (textContent = "x") writes into the one Text a
//! parent has when nobody could tell the difference, and makes a new Text whenever somebody could.
//!
//! - Taken: the node, its slab generation and the parent's child list stay, the data and the
//!   length are the new ones (short, long and non-ASCII), the document's tree version moves, and
//!   the children changed steps of the parent run once.
//! - Not taken, one case each: the Text is held; it has rare data; it is not the only child; the
//!   only child is an element, a comment or a CDATA section; the new or the old text is empty; an
//!   observer is on the parent or above it; a range starts or ends in the parent; the document had a
//!   NodeIterator; the parent is a shadow host, a slot, or of a kind with children changed steps; a
//!   generic step takes a Text. An observer and a range elsewhere in the document are no reason.
//! - Out of memory changes nothing.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const NodeRef = dom.slot_helpers.NodeRef;
const node_steps = dom.node_steps;
const RegisteredObserver = dom.node_base.RegisteredObserverType;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,
    body: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.body = try self.element("body");
        _ = try interfaces.Node.call_appendChild(self.document, self.body);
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

    /// A `name` element in the document whose one child is a Text of `data`.
    fn withText(self: *Page, name: []const u8, data: []const u8) !Node {
        const node = try self.element(name);
        _ = try interfaces.Node.call_appendChild(self.body, node);
        _ = try interfaces.Node.call_appendChild(node, try interfaces.Document.call_createTextNode(self.document, str(data)));
        return node;
    }

    /// The version a cache over the document's tree is keyed on.
    fn version(self: *Page) u64 {
        return dom.refcount.treeVersion(self.document).?;
    }
};

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn write(node: Node, data: []const u8) !void {
    try interfaces.Node.set_textContent(node, str(data));
}

fn dataOf(node: *NodeBase) []const u8 {
    return dom.character_data.dataOf(node.instance()).?;
}

/// Writes `data` into `node`; whether its first child is the same node, never freed, as before.
fn keepsTextOver(node: Node, data: []const u8) !bool {
    const before = NodeRef.to(base(node).firstChild().?).?;
    try write(node, data);
    const after = base(node).firstChild() orelse return false;
    if (after.next_sibling != null) return error.TestMoreThanOneChild;
    try testing.expectEqualStrings(data, dataOf(after));
    return before.is(after);
}

test "a text nobody holds takes the new data and stays the parent's one child" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const p = try page.withText("p", "one");
    const long = "a text longer than the word the node keeps its short data in, and so in a block of its own";
    // Short, long, long again, short again, non-ASCII, and white space the documents share.
    for ([_][]const u8{ "two", long, long ++ long, "3", "caf\u{e9} \u{1F600}", "\n            " }) |data| {
        const version = page.version();
        try testing.expect(try keepsTextOver(p, data));
        try testing.expect(page.version() != version);
        const text = base(p).firstChild().?;
        try testing.expectEqual(base(p), text.parent_node.?);
        try testing.expectEqual(text, base(p).lastChild().?);
        try testing.expect(text.is_connected);
    }
    // The length is in UTF-16 code units.
    try write(p, "caf\u{e9} \u{1F600}");
    try testing.expectEqual(@as(u32, 7), try interfaces.CharacterData.get_length(base(p).firstChild().?.instance()));
    // In no document, and under a fragment.
    const detached = try page.element("p");
    _ = try interfaces.Node.call_appendChild(detached, try interfaces.Document.call_createTextNode(page.document, str("a")));
    try testing.expect(try keepsTextOver(detached, "b"));
    dom.node_creation.destroyUninserted(detached);
    const fragment = try interfaces.Document.call_createDocumentFragment(page.document);
    _ = try interfaces.Node.call_appendChild(fragment, try interfaces.Document.call_createTextNode(page.document, str("a")));
    try testing.expect(try keepsTextOver(fragment, "b"));
    dom.node_creation.destroyUninserted(fragment);
}

test "a short text over a short text allocates nothing" {
    var counting = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(counting.allocator());
    defer page.close();
    const p = try page.withText("p", "one");
    try write(p, "two");
    const allocations = counting.allocations;
    try write(p, "three");
    try testing.expectEqual(allocations, counting.allocations);
}

test "a text something holds keeps its data, and the parent gets another" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const p = try page.withText("p", "one");
    const held = base(p).firstChild().?;
    dom.refcount.holderRef(held);
    try testing.expect(!try keepsTextOver(p, "two"));
    try testing.expectEqualStrings("one", dataOf(held));
    try testing.expectEqual(@as(?*NodeBase, null), held.parent_node);
    dom.refcount.holderDeref(held);
    // Its successor is nobody's.
    try testing.expect(try keepsTextOver(p, "three"));

    // Rare data: where a node's listeners and its assigned slot are.
    const rare = try page.withText("p", "one");
    _ = (try dom.slot_helpers.ensureSlottable(base(rare).firstChild().?)).?;
    try testing.expect(!try keepsTextOver(rare, "two"));
}

test "only a lone, non-empty text is written into" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // Another child, before or after it.
    const two = try page.withText("p", "one");
    _ = try interfaces.Node.call_appendChild(two, try page.element("b"));
    try testing.expect(!try keepsTextOver(two, "two"));
    const after = try page.withText("p", "one");
    _ = try interfaces.Node.call_insertBefore(after, try interfaces.Document.call_createComment(page.document, str("c")), base(after).firstChild().?.instance());
    try testing.expect(!try keepsTextOver(after, "two"));
    // A lone child that is no Text.
    const lone = try page.element("p");
    _ = try interfaces.Node.call_appendChild(page.body, lone);
    _ = try interfaces.Node.call_appendChild(lone, try interfaces.Document.call_createComment(page.document, str("c")));
    try testing.expect(!try keepsTextOver(lone, "two"));
    try testing.expectEqual(NodeBase.TEXT_NODE, base(lone).firstChild().?.node_type);
    // No child at all, and the empty string: no Text.
    const none = try page.element("p");
    _ = try interfaces.Node.call_appendChild(page.body, none);
    try write(none, "x");
    try testing.expectEqualStrings("x", dataOf(base(none).firstChild().?));
    try write(none, "");
    try testing.expectEqual(@as(?*NodeBase, null), base(none).firstChild());
    // A Text of the empty string, which script can make.
    const empty = try page.withText("p", "");
    try testing.expect(!try keepsTextOver(empty, "x"));
}

/// An observer of attributes alone: no record of these changes is for it. It is named by an Instance of the heap that lives as
/// long as the test - the page's document stands in for one - since a removal keeps its generation (transient observers).
fn observe(page: *const Page, node: Node) !*RegisteredObserver {
    return base(node).appendRegisteredObserver(RegisteredObserver.initFromPtr(@ptrCast(page.document), .{ .attributes = true, .subtree = true }));
}

test "an observer above the parent, a range in it and an iterator of its document get a new text" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const p = try page.withText("p", "one");
    const beside = try page.withText("p", "beside");

    // A page that has both somewhere else, as one with a focused element, a selection or a widget has.
    const elsewhere = try observe(&page, beside);
    defer base(beside).removeRegisteredObserver(elsewhere);
    const range = try interfaces.Document.call_createRange(page.document);
    defer runtime.Instance.deinit(range);
    try interfaces.Range.call_selectNodeContents(range, beside);
    const seen = base(page.document).documentBits();
    try testing.expect(seen.mutation_observers_seen and seen.live_ranges_seen);
    try testing.expect(try keepsTextOver(p, "two"));

    // On the parent, and on an ancestor of it.
    for ([_]Node{ p, page.body }) |node| {
        const registered = try observe(&page, node);
        defer base(node).removeRegisteredObserver(registered);
        try testing.expect(!try keepsTextOver(p, "three"));
    }
    try testing.expect(try keepsTextOver(p, "four"));

    // What a range in the parent shows: the removal of its child moves the boundary point.
    try interfaces.Range.call_setStart(range, p, 1);
    try testing.expect(!try keepsTextOver(p, "five"));
    try testing.expectEqual(@as(u32, 0), try interfaces.AbstractRange.get_startOffset(range));
    try interfaces.Range.call_selectNodeContents(range, beside);
    try testing.expect(try keepsTextOver(p, "six"));

    // An iterator's reference may be anywhere.
    seen.node_iterators_seen = true;
    try testing.expect(!try keepsTextOver(p, "seven"));
}

test "a parent whose kind reads its children's change gets a new text" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // HTML's children changed steps are these kinds', and a title's, which read the text alone; a media element has
    // steps for each child.
    for ([_][]const u8{ "style", "script", "textarea", "audio" }) |name| {
        try testing.expect(!try keepsTextOver(try page.withText(name, "a{}"), "b{}"));
    }
    // A slot's fallback content, and a shadow host's text, which a slot is assigned.
    try testing.expect(!try keepsTextOver(try page.withText("slot", "one"), "two"));
    const host = try page.withText("div", "one");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_, .slotAssignment = null });
    defer interfaces.ShadowRoot.deinit(shadow);
    try testing.expect(!try keepsTextOver(host, "two"));
    // Kinds with steps of their own that no text child reaches, and a title.
    for ([_][]const u8{ "option", "a", "td", "b", "title" }) |name| {
        try testing.expect(try keepsTextOver(try page.withText(name, "one"), "two"));
    }
}

const Count = struct {
    // Per test, reset before each measurement.
    var changed: usize = 0;
    var texts: usize = 0;

    fn childrenChanged(_: *NodeBase, _: node_steps.ChildrenChange) bool {
        changed += 1;
        return true;
    }
    fn insertion(node: *NodeBase) bool {
        if (node.node_type != NodeBase.TEXT_NODE) return false;
        texts += 1;
        return true;
    }
    fn removing(node: *NodeBase, _: ?*NodeBase) bool {
        return insertion(node);
    }
};

test "the parent's children changed steps run once, and a generic step for a text gets a new text" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const p = try page.withText("p", "one");
    // A Debug build's audit calls the steps the dispatch skipped too.
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    {
        const registries = dom.mutation.overrideRegistriesForTest();
        defer registries.restore();
        node_steps.registerChildrenChanged(.{ .run = &Count.childrenChanged });
        Count.changed = 0;
        try testing.expect(try keepsTextOver(p, "two"));
        try testing.expectEqual(@as(usize, 1), Count.changed);
    }
    {
        const registries = dom.mutation.overrideRegistriesForTest();
        defer registries.restore();
        node_steps.registerInsertion(.{ .run = &Count.insertion, .filter = .{ .connected = true } });
        Count.texts = 0;
        try testing.expect(!try keepsTextOver(p, "three"));
        try testing.expectEqual(@as(usize, 1), Count.texts);
    }
    {
        const registries = dom.mutation.overrideRegistriesForTest();
        defer registries.restore();
        node_steps.registerRemoving(.{ .run = &Count.removing, .filter = .{ .connected = true, .subtree_root = true } });
        Count.texts = 0;
        try testing.expect(!try keepsTextOver(p, "four"));
        try testing.expectEqual(@as(usize, 1), Count.texts);
    }
}

test "document.title writes into the Text the title element has, and a first title makes one" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // In the document's own order: a body needs an html element round it for a title to be looked for.
    const root = try page.element("html");
    _ = try interfaces.Node.call_removeChild(page.document, page.body);
    _ = try interfaces.Node.call_appendChild(page.document, root);
    _ = try interfaces.Node.call_appendChild(root, try page.element("head"));
    _ = try interfaces.Node.call_appendChild(root, page.body);
    try interfaces.Document.set_title(page.document, str("one"));
    const title = base(root).firstChild().?.firstChild().?;
    const text = NodeRef.to(title.firstChild().?).?;
    for ([_][]const u8{ "two", "a title that is longer than the words a node keeps its short data in", "three" }) |given| {
        const before = page.version();
        try interfaces.Document.set_title(page.document, str(given));
        try testing.expect(text.is(title.firstChild().?));
        try testing.expect(title.firstChild().?.next_sibling == null);
        try testing.expectEqualStrings(given, dataOf(title.firstChild().?));
        try testing.expect(page.version() != before);
        var read = try interfaces.Document.get_title(page.document);
        defer read.deinit(page.document.ctx.allocator);
        try testing.expectEqualStrings(given, read.asSlice());
    }
    // An empty title leaves the element with no Text.
    try interfaces.Document.set_title(page.document, str(""));
    try testing.expect(title.firstChild() == null);
}

test "out of memory leaves the text as it was" {
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var page: Page = undefined;
    try page.open(failing.allocator());
    defer page.close();
    const p = try page.withText("p", "one");
    try testing.expect(try keepsTextOver(p, "two"));
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, write(p, "a text longer than the word the node keeps its short data in"));
    failing.fail_index = std.math.maxInt(usize);
    try testing.expectEqualStrings("two", dataOf(base(p).firstChild().?));
}
