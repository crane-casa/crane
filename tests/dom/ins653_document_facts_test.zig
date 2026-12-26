//! ins653 D17 (GitHub #653, [ruling ins653-30]): four of a document's sticky facts
//! (NodeBase.DocumentBits), each set at the one place its thing is first made and asked by a
//! mutation before the steps that act on nothing else.
//!
//! - `shadow_trees_seen`: Element's "attach a shadow root"; the slot steps of insert and remove.
//! - `style_resources_seen`: StyleEngine.ensureResourceState; the style resources' children changed step.
//! - `element_styles_seen`: dom.style.element_style.of; the CSS transitions' removing step.
//! - `form_owners_seen`: a parser form association, a form with past names, a form-associated
//!   custom element's definition; the form owner reset of a mutation and of an attribute change.
//!
//! - `expect_links_seen` (D19): document_rendering.blockExpectLink; the internal resource links' step
//!   of an insertion and of an ID or name change.
//!
//! For each: with the bit clear in a new document the fact is unset, making the thing sets it, and
//! the step it gates then RUNS - tested by what the step does, with the Debug audit off, so a
//! missing bit fails here by the step it lost and not by the audit. Adoption carries every fact
//! about nodes both ways and never the one about the old document's own style engine. A cloned
//! document, a template's contents owner document and an XML document start with none.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const Bits = NodeBase.DocumentBits;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

fn base(node: Node) *NodeBase {
    return dom.instance_bridge.getNodeBase(node).?;
}

fn bits(document: Node) Bits {
    return base(document).documentBits().*;
}

fn append(parent: Node, child: Node) !void {
    _ = try interfaces.Node.call_appendChild(parent, child);
}

fn remove(parent: Node, child: Node) !void {
    _ = try interfaces.Node.call_removeChild(parent, child);
}

/// A document with a html element, connected.
const Page = struct {
    document: Node,
    html: Node,

    fn close(self: Page) void {
        interfaces.Document.deinit(self.document);
    }

    fn element(self: Page, name: []const u8) !Node {
        return interfaces.Document.call_createElement(self.document, str(name), .notPassed());
    }

    fn child(self: Page, name: []const u8) !Node {
        const made = try self.element(name);
        try append(self.html, made);
        return made;
    }
};

const World = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,

    fn open(self: *World) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator), .ctx = try runtime.ContextData.init(testing.allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
    }

    fn close(self: *World) void {
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn page(self: *World) !Page {
        return self.pageOf("text/html", .html);
    }

    fn pageOf(self: *World, content_type: []const u8, kind: dom.document_internals.DocType) !Page {
        const document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(document, content_type);
        try dom.document_internals.setDocumentType(document, kind);
        const html = try interfaces.Document.call_createElement(document, str("html"), .notPassed());
        try append(document, html);
        return .{ .document = document, .html = html };
    }
};

const ComputedStyle = @typeInfo(@FieldType(dom.style.element_style.Cached, "style")).pointer.child;

/// A style of no use but to be cached.
fn cacheStyle(element: Node) !*dom.style.ElementStyle {
    const state = dom.style.element_style.of(element) orelse return error.NoStyleState;
    const style = try ComputedStyle.initial(testing.allocator);
    state.setCached(.{ .style = style, .key = .{ .tree_version = 1, .generation = 1, .singletons = @splat(0) }, .@"volatile" = false, .rendered = .yes });
    return state;
}

test "attaching a shadow root marks the document, and its hosts' children are assigned their slots" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try testing.expect(!bits(page.document).shadow_trees_seen);

    const host = try page.child("div");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_, .slotAssignment = null });
    defer interfaces.ShadowRoot.deinit(shadow);
    try dom.node_document.set(shadow, page.document);
    try testing.expect(bits(page.document).shadow_trees_seen);
    const slot = try page.element("slot");
    try append(shadow, slot);
    // Insert step 7.4: the host's new child is assigned the slot.
    const child = try page.element("p");
    try append(host, child);
    try testing.expectEqual(@as(?Node, slot), dom.shadow_dom_algorithms.assignedSlotOf(child));
    // Remove step 8: and loses it.
    try remove(host, child);
    try testing.expectEqual(@as(?Node, null), dom.shadow_dom_algorithms.assignedSlotOf(child));
    try append(host, child);
    // Remove step 10: a slot that leaves the shadow tree takes its assignments with it.
    try remove(shadow, slot);
    try testing.expectEqual(@as(?Node, null), dom.shadow_dom_algorithms.assignedSlotOf(child));
    dom.node_creation.destroyUninserted(slot);
}

test "keeping style resources marks the document, and a children change calls their step from then on" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try testing.expect(!bits(page.document).style_resources_seen);
    const steps = dom.node_steps.genericSteps(.children_changed, base(page.html), true, false);

    // What the step does needs a document an engine shows: tests/html/ins653_style_resources_fact_test.zig.
    const engine = dom.style.hooks.engineOf(page.document) orelse return error.NoStyleEngine;
    _ = try engine.ensureResourceState(page.document);
    try testing.expect(bits(page.document).style_resources_seen);
    try testing.expectEqual(steps + 1, dom.node_steps.genericSteps(.children_changed, base(page.html), true, false));
}

test "an element's style state marks the document, and a removed element's style is no before-change style" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const child = try page.child("p");
    const parent = try page.child("section");
    const inner = try page.element("span");
    try append(parent, inner);
    try testing.expect(!bits(page.document).element_styles_seen);

    const state = try cacheStyle(child);
    try testing.expect(bits(page.document).element_styles_seen);
    const inner_state = try cacheStyle(inner);
    for ([_]*dom.style.ElementStyle{ state, inner_state }) |its| try testing.expectEqual(.yes, its.cached.?.rendered);
    // The removed element's own, and a descendant's.
    try remove(page.html, child);
    try testing.expectEqual(.no, state.cached.?.rendered);
    try remove(page.html, parent);
    try testing.expectEqual(.no, inner_state.cached.?.rendered);
    dom.node_creation.destroyUninserted(child);
    dom.node_creation.destroyUninserted(parent);
}

test "a parser form association marks the document, and a removal that parts the two ends it" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const form = try page.child("form");
    const control = try page.child("input");
    try testing.expect(!bits(page.document).form_owners_seen);
    const Association = dom.document_internals.ParserFormAssociation;
    const association: Association = .{
        .control = control,
        .control_generation = runtime.SlabAllocator.generationOf(control),
        .form = form,
        .form_generation = runtime.SlabAllocator.generationOf(form),
    };
    try dom.document_internals.addParserFormAssociation(page.document, association);
    try testing.expect(bits(page.document).form_owners_seen);
    // HTML removing steps step 4: "if removedNode is a form-associated element with a non-null form
    // owner and removedNode and its form owner are no longer in the same tree, then reset".
    try remove(page.html, control);
    try testing.expectEqual(@as(usize, 0), dom.document_internals.parserFormAssociations(page.document).?.count());
    try append(page.html, control);
    // HTML 4.10.18.3: a form attribute set on the control resets it too.
    try dom.document_internals.addParserFormAssociation(page.document, association);
    try interfaces.Element.call_setAttribute(control, str("form"), .{ .domstring = str("elsewhere") });
    try testing.expectEqual(@as(usize, 0), dom.document_internals.parserFormAssociations(page.document).?.count());
}

test "a form with past names marks its document" {
    // What the bit lets run - a control that changes its owner leaves the map - needs an agent's
    // registry: tests/html/fn_form_past_names_test.zig.
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const form = try page.child("form");
    try testing.expect(!bits(page.document).form_owners_seen);
    var registry = dom.form_past_names.Registry.init(testing.allocator);
    defer registry.deinit();
    try registry.add(form);
    try testing.expect(bits(page.document).form_owners_seen);
}

test "a form-associated custom element's definition marks its document, and no other definition does" {
    // What the bit lets run - its owner reset where a mutation moves it - is
    // tests/html/ce_form_owner_reset_test.zig's.
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const plain = try page.child("x-plain");
    const face = try page.child("x-face");
    inline for (.{ .{ plain, false }, .{ face, true } }) |case| {
        const definition = try dom.custom_elements.Definition.initTraced(testing.allocator, "x-any", "x-any", .{ .hold = .{}, .context = null });
        defer definition.deinit();
        definition.form_associated = case[1];
        dom.custom_elements.setDefinition(case[0], definition);
        try testing.expectEqual(case[1], bits(page.document).form_owners_seen);
        dom.custom_elements.setDefinition(case[0], null);
    }
}

/// Every fact set. The two that say a static list may count on a tree of the document are none: they end with the first element that
/// leaves one (sel667_tree_lists_test.zig).
const all: Bits = facts: {
    var bits_set: Bits = @bitCast(@as(u64, std.math.maxInt(u64)));
    bits_set.tree_lists = false;
    bits_set.detached_tree_lists = false;
    break :facts bits_set;
};

test "adoption carries every fact about nodes to the new document, both ways, and none about a style engine" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    inline for (.{ true, false }) |out| {
        const marked = try world.page();
        defer marked.close();
        const clear = try world.page();
        defer clear.close();
        base(marked.document).documentBits().* = all;
        try testing.expectEqual(@as(u64, 0), @as(u64, @bitCast(bits(clear.document))));
        const from = if (out) marked else clear;
        const to = if (out) clear else marked;
        const moved = try from.child("p");
        try append(to.html, moved);
        try testing.expect(interfaces.Node.get_ownerDocument(moved) catch null == to.document);
        // The marked document keeps all it has; the clear one takes what is about nodes, and only
        // where the nodes came FROM the marked one.
        try testing.expectEqual(@as(u64, @bitCast(all)), @as(u64, @bitCast(bits(marked.document))));
        const expected: Bits = if (out) Bits.carried_by_adoption else .{};
        try testing.expectEqual(@as(u64, @bitCast(expected)), @as(u64, @bitCast(bits(clear.document))));
        try testing.expect(!bits(clear.document).styles_read and !bits(clear.document).style_resources_seen);
        // And the node that came back the other way: its first document has it again.
        try append(from.html, moved);
        try testing.expect(interfaces.Node.get_ownerDocument(moved) catch null == from.document);
        try testing.expectEqual(@as(u64, @bitCast(all)), @as(u64, @bitCast(bits(marked.document))));
    }
}

test "an adopted host's children are still assigned in its new document" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const other = try world.page();
    defer other.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const host = try page.child("div");
    const shadow = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_, .slotAssignment = null });
    defer interfaces.ShadowRoot.deinit(shadow);
    try dom.node_document.set(shadow, page.document);
    const slot = try page.element("slot");
    try append(shadow, slot);
    try testing.expect(!bits(other.document).shadow_trees_seen);
    try append(other.html, host);
    try testing.expect(bits(other.document).shadow_trees_seen);
    const child = try other.element("p");
    try append(host, child);
    try testing.expectEqual(@as(?Node, slot), dom.shadow_dom_algorithms.assignedSlotOf(child));
}

test "a cloned document, a template's contents owner and an XML document start with no fact and mark their own" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    base(page.document).documentBits().* = all;

    // "Clone a node": the copy is a document of its own, whose nodes were made in it.
    const copy = try interfaces.Node.call_cloneNode(page.document, .passed(true));
    defer interfaces.Document.deinit(copy);
    try testing.expectEqual(@as(u64, 0), @as(u64, @bitCast(bits(copy))));

    // HTML 4.12.3: the template's contents owner document is another, inert document.
    const template = try page.child("template");
    const content = try interfaces.HTMLTemplateElement.get_content(template);
    const owner = (try interfaces.Node.get_ownerDocument(content)) orelse return error.NoContentsOwner;
    try testing.expect(owner != page.document);
    try testing.expectEqual(@as(u64, 0), @as(u64, @bitCast(bits(owner))));

    const xml = try world.pageOf("application/xml", .xml);
    defer xml.close();
    try testing.expectEqual(@as(u64, 0), @as(u64, @bitCast(bits(xml.document))));

    for ([_]Node{ copy, owner, xml.document }) |document| {
        const element = try interfaces.Document.call_createElementNS(document, str("http://www.w3.org/1999/xhtml"), str("p"), .notPassed());
        _ = dom.style.element_style.of(element) orelse return error.NoStyleState;
        try testing.expectEqual(@as(u64, @bitCast(Bits{ .element_styles_seen = true })), @as(u64, @bitCast(bits(document))));
        dom.node_creation.destroyUninserted(element);
    }
}

test "an expect link that blocks rendering marks the document, and an inserted element and an ID change process it" {
    var world: World = undefined;
    try world.open();
    defer world.close();
    const page = try world.page();
    defer page.close();
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    const rendering = dom.document_rendering;
    try testing.expect(!bits(page.document).expect_links_seen);

    const link = try page.child("link");
    try interfaces.Element.call_setAttribute(link, str("rel"), .{ .domstring = str("expect") });
    try interfaces.Element.call_setAttribute(link, str("href"), .{ .domstring = str("#there") });
    try rendering.blockExpectLink(link);
    try testing.expect(rendering.isExpectLink(page.document, link));
    try testing.expect(bits(page.document).expect_links_seen);

    // HTML insertion steps, step 3: an element that is none of its business leaves it, the one it
    // names ends it (here because the document is not loading: process internal resource link 5).
    _ = try page.child("div");
    const other = try page.element("div");
    try interfaces.Element.set_id(other, str("elsewhere"));
    try append(page.html, other);
    try testing.expect(rendering.isExpectLink(page.document, link));
    const target = try page.element("div");
    try interfaces.Element.set_id(target, str("there"));
    try append(page.html, target);
    try testing.expect(!rendering.isExpectLink(page.document, link));

    // The attribute change steps 4.6.8.6 gives every element: an ID given in place.
    try remove(page.html, target);
    try rendering.blockExpectLink(link);
    const later = try page.child("div");
    try testing.expect(rendering.isExpectLink(page.document, link));
    try interfaces.Element.set_id(later, str("there"));
    try testing.expect(!rendering.isExpectLink(page.document, link));

    // The set is the document's own: one that adopts from it starts with none.
    const second = try world.page();
    defer second.close();
    _ = try interfaces.Document.call_adoptNode(second.document, target);
    try testing.expect(!bits(second.document).expect_links_seen);
}
