//! What an update of the styles asks of each element whose style it made again: whether its box takes something from the element's state, which no style says
//! (dom/layout_source.zig `restyled`, `mayHaveState`; GitHub #2333). Of 501 elements with another color, 4 % of an update's instructions were that question: it
//! found the element's data twice, and its parent's in the same long way.
//!
//! - Guarded: on random elements in every kind of place the answer is the one of before, which is kept here.
//! - Counted: the question, beside the one of before.
const std = @import("std");
const dom = @import("dom");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;
const layout_source = dom.layout_source;
const element_data = dom.element_data;
const NodeBase = dom.NodeBase;

/// The question as it was asked before: the data of each of the two elements from its instance, and the attributes from the node once more.
const before = struct {
    fn mayHaveState(node: *const NodeBase) bool {
        const data = element_data.ofNode(node) orelse return false;
        return data.name.is(.html, "select") or data.name.is(.html, "details") or !cannotBeEditingRoot(node, data);
    }

    fn cannotBeEditingRoot(node: *const NodeBase, data: element_data.View) bool {
        if (element_data.mayHaveNamed(node, &editable_attribute)) return false;
        if (isTextControl(data)) return false;
        const above = node.parent_node orelse return false;
        const parent = element_data.ofNode(above) orelse return dom.retarget.isShadowRoot(above);
        return !isTextControl(parent);
    }

    const editable_attribute: dom.attribute_names.NameSet = .of(&.{"contenteditable"});

    fn isTextControl(data: element_data.View) bool {
        const local = data.localName();
        return std.mem.eql(u8, local, "input") or std.mem.eql(u8, local, "textarea");
    }
};

/// A document of random elements: text controls, and elements of the same names in other namespaces, whose parent is an element, a text control, the document, a
/// shadow root or a template's contents, with an attribute of the name in a namespace and in none, in upper case, and with one that went again.
const world =
    \\{
    \\  const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
    \\  const pick = (list) => list[Math.floor(rand() * list.length)];
    \\  const html = 'http://www.w3.org/1999/xhtml', svg = 'http://www.w3.org/2000/svg', math = 'http://www.w3.org/1998/Math/MathML';
    \\  const names = [[html, 'div'], [html, 'div'], [html, 'span'], [html, 'p'], [html, 'x-own'], [html, 'input'], [html, 'textarea'], [html, 'select'], [html, 'details'], [html, 'option'], [html, 'p:input'], [html, 'inputs'], [html, 'template'],
    \\    [svg, 'svg'], [svg, 'g'], [svg, 'input'], [svg, 'select'], [math, 'mi'], [math, 'textarea'], [null, 'input'], [null, 'details'], ['urn:x', 'x:textarea']];
    \\  const attributes = [(e) => e.setAttributeNS(null, 'contenteditable', pick(['', 'true', 'false', 'plaintext-only', 'x'])), (e) => e.setAttributeNS('urn:x', 'x:contenteditable', ''), (e) => e.setAttributeNS(null, 'CONTENTEDITABLE', ''),
    \\    (e) => e.setAttribute('class', 'a'), (e) => e.setAttribute('id', 'i'), (e) => { e.setAttributeNS(null, 'contenteditable', ''); e.removeAttribute('contenteditable'); }];
    \\  const element = () => { const e = document.createElementNS(...pick(names)); while (rand() < 0.4) pick(attributes)(e); return e; };
    \\  const places = [document.body];
    \\  document.body.replaceChildren();
    \\  for (let i = 0; i < 300; i++) {
    \\    const e = element(); pick(places).append(...(rand() < 0.3 ? ['text', e] : [e])); places.push(e);
    \\    if (e.localName === 'template' && e.content) places.push(e.content);
    \\    if (e.attachShadow && rand() < 0.5) try { places.push(e.attachShadow({ mode: 'open' })); } catch {}
    \\  }
    \\  const root = pick([document.documentElement, element()]); document.replaceChildren(root); if (!document.body) root.append(...places[0].childNodes);
    \\}
;

/// The elements of the page's document, with those of its shadow trees and of its templates' contents.
fn elementsOf(page: helpers.Page) !std.ArrayList(*NodeBase) {
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    const base = dom.instance_bridge.getNodeBase(document) orelse return error.NoNodeBase;
    var found: std.ArrayList(*NodeBase) = .empty;
    errdefer found.deinit(a);
    var walk: dom.tree_helpers.HostIncludingWalk = .init(base);
    while (walk.next()) |node| if (node.node_type == NodeBase.ELEMENT_NODE) try found.append(a, node);
    return found;
}

/// The answers that came, and the kinds of places that the elements were in.
const Met = struct {
    states: [2]usize = .{ 0, 0 },
    roots: [2]usize = .{ 0, 0 },
    above: std.EnumArray(enum { element, text_control, shadow_root, other, nothing }, usize) = .initFill(0),

    fn ask(self: *Met, node: *const NodeBase) !void {
        const data = element_data.ofNode(node) orelse return error.NoData;
        errdefer std.debug.print("{s} in {?s}, in a node of type {?d}\n", .{ data.localName(), data.name.namespace_uri, if (node.parent_node) |parent| parent.node_type else null });
        const state = layout_source.mayHaveState(node);
        try std.testing.expectEqual(before.mayHaveState(node), state);
        const root = layout_source.cannotBeEditingRoot(node, data);
        try std.testing.expectEqual(before.cannotBeEditingRoot(node, data), root);
        self.states[@intFromBool(state)] += 1;
        self.roots[@intFromBool(root)] += 1;
        self.above.getPtr(if (node.parent_node) |parent| (if (element_data.ofNode(parent)) |its|
            (if (before.isTextControl(its)) .text_control else .element)
        else if (dom.retarget.isShadowRoot(parent)) .shadow_root else .other) else .nothing).* += 1;
    }
};

fn sameAnswers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var met: Met = .{};
    for (0..40) |round| {
        const seed = std.testing.random_seed +% round;
        errdefer std.debug.print("seed {d}\n", .{seed});
        const script = try std.fmt.allocPrint(a, "globalThis.seed = {d}; {s}", .{ seed, world });
        defer a.free(script);
        try page.run(script);
        var elements = try elementsOf(page);
        defer elements.deinit(a);
        for (elements.items) |node| try met.ask(node);
        try page.run("globalThis.gone = document.documentElement; gone.remove(); document.append(document.createElement('html')); document.documentElement.append(document.createElement('head'), document.createElement('body'));");
        try met.ask(elements.items[0]);
    }
    // Each answer and each place was met, so the answers are not the same for want of a question.
    for (met.states ++ met.roots ++ met.above.values) |times| try std.testing.expect(times >= 40);
}

test "what an update asks of a restyled element has the answer of before, whatever the element and wherever it is" {
    try helpers.onFreshThread(sameAnswers);
}

fn askAll(elements: []const *NodeBase, comptime ask: fn (*const NodeBase) bool) !void {
    var yes: usize = 0;
    for (elements) |node| yes += @intFromBool(ask(node));
    try std.testing.expectEqual(0, yes);
}

fn counted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div><p class=a>x<b id=i>y</b></p></div>'.repeat(300);");
    var elements = try elementsOf(page);
    defer elements.deinit(a);
    // (The root's parent is the document, which may be in design mode: of it the answer is that it may.)
    const asked = elements.items[1..];
    const now = try instruction_count.perCall(1, 5, askAll, .{ asked, layout_source.mayHaveState });
    const then = try instruction_count.perCall(1, 5, askAll, .{ asked, before.mayHaveState });
    errdefer std.debug.print("{d} instructions an element, and {d} before\n", .{ now / asked.len, then / asked.len });
    // Most of it is what a Debug build checks of each read, and there is one read less of three: 3,716 and 4,507 instructions on Linux x86_64.
    try std.testing.expect(now * 7 <= then * 6);
}

test "what an update asks of a restyled element costs at most six sevenths of what it did" {
    try helpers.onFreshThread(counted);
}
