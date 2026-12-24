//! ins653 (GitHub #653): what the removal of ONE node asks of the page around it. A page somebody works in - a pointer
//! moved over it, an element was focused, a dialog or a popover was shown, styles were read - has the document's facts
//! `designations_seen`, `top_layer_seen` and `element_styles_seen` (NodeBase.DocumentBits) for good. They say that some
//! element of it was named by a pointer state, the focused area or the top layer, that some element has a style state; and
//! each element keeps whether it is one (NodeBase.ChildFacts). So the removal of an element that none of them named, and
//! that holds no other node, calls none of the steps that end such a thing (dom.node_steps): the pointer states', the focus
//! fixup, fullscreen's and the popovers', the CSS transitions'.
//!
//! What those steps do for the element that IS one: tests/dom/ins653_document_bits_test.zig,
//! tests/dom/ins653_document_facts_test.zig and the page tests of each. The last test holds the two together: with the
//! steps' own answer, a Debug build's audit of every step a dispatch skipped fails on one that had something to do.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const Instance = real_nodes.Instance;
const baseOf = real_nodes.baseOf;
const node_steps = dom.node_steps;

const Page = struct {
    nodes: real_nodes.Nodes = undefined,
    document: *Instance = undefined,
    html: *Instance = undefined,

    fn open(self: *Page) !void {
        try self.nodes.open(testing.allocator);
        self.document = try self.nodes.document();
        self.html = try self.nodes.element(self.document, "html");
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        self.nodes.close();
    }

    /// A new element, the last child of `parent`.
    fn add(self: *Page, parent: *Instance, name: []const u8) !*Instance {
        const element = try self.nodes.element(self.document, name);
        return interfaces.Node.call_appendChild(parent, element);
    }
};

/// How many generic removing steps the removal of `node` from its connected parent calls.
fn removingSteps(node: *Instance) usize {
    return node_steps.genericSteps(.removing, baseOf(node), true, true);
}

test "the removal of an element no designation ever named calls no step for one, and that of one that was does for good" {
    var page: Page = .{};
    try page.open();
    defer page.close();
    const hovered = try page.add(page.html, "p");
    const focused = try page.add(page.html, "input");
    const other = try page.add(page.html, "p");
    try testing.expectEqual(@as(usize, 0), removingSteps(other));

    dom.pointer_states.set(page.document, .hovered, hovered);
    dom.focused_area.set(page.document, focused);
    // The pointer states' and the focus fixup, for each of the two: a bit says that one of them named it, not which.
    try testing.expectEqual(@as(usize, 2), removingSteps(hovered));
    try testing.expectEqual(@as(usize, 2), removingSteps(focused));
    try testing.expectEqual(@as(usize, 0), removingSteps(other));

    // An element with a child, or a shadow root, may hold the one.
    const child = try page.add(other, "b");
    try testing.expectEqual(@as(usize, 2), removingSteps(other));
    try testing.expectEqual(@as(usize, 0), removingSteps(child));
    const host = try page.add(page.html, "section");
    try testing.expectEqual(@as(usize, 0), removingSteps(host));
    _ = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    try testing.expectEqual(@as(usize, 2), removingSteps(host));

    // It named the two once: they may still be what a pointer capture or a later read finds.
    dom.pointer_states.set(page.document, .hovered, null);
    dom.focused_area.set(page.document, null);
    try testing.expectEqual(@as(usize, 2), removingSteps(hovered));
    try testing.expectEqual(@as(usize, 2), removingSteps(focused));

    // Where script scrolled an element, the step that ends its place is the third, for one that was named alone (GitHub #1125).
    dom.layout_source.markScrolled(page.document, child);
    try testing.expectEqual(@as(usize, 3), removingSteps(child));
    try testing.expectEqual(@as(usize, 3), removingSteps(other));
    try testing.expectEqual(@as(usize, 3), removingSteps(hovered));
    const last = try page.add(page.html, "i");
    try testing.expectEqual(@as(usize, 0), removingSteps(last));
}

test "the removal of an element whose style nothing asked for calls no CSS transitions' step, alone or in a subtree" {
    var page: Page = .{};
    try page.open();
    defer page.close();
    const styled = try page.add(page.html, "p");
    const plain = try page.add(page.html, "p");
    const section = try page.add(page.html, "section");
    const inner = try page.add(section, "b");
    _ = dom.style.element_style.of(styled) orelse return error.NoStyleState;
    try testing.expectEqual(@as(usize, 1), removingSteps(styled));
    try testing.expectEqual(@as(usize, 0), removingSteps(plain));
    // A descendant of what is removed is asked for itself.
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.removing, baseOf(inner), true, false));
    _ = dom.style.element_style.of(inner) orelse return error.NoStyleState;
    try testing.expectEqual(@as(usize, 1), node_steps.genericSteps(.removing, baseOf(inner), true, false));
    try testing.expectEqual(@as(usize, 0), removingSteps(section));
}

test "the removal of an element that was never in the top layer calls neither of its steps, alone or in a subtree" {
    var page: Page = .{};
    try page.open();
    defer page.close();
    const shown = try page.add(page.html, "div");
    const pressed = try page.add(page.html, "p");
    const section = try page.add(page.html, "section");
    const inner = try page.add(section, "b");
    const state = (try dom.top_layer.ofDocument(page.document, true)) orelse return error.NoTopLayer;
    // Each step asks for one element: a subtree's is asked for itself.
    for ([_]*Instance{ shown, pressed, section, inner }) |element| try testing.expectEqual(@as(usize, 0), removingSteps(element));
    const entry = try state.pin(shown);
    state.setPointerdownTarget(pressed);
    try testing.expectEqual(@as(usize, 2), removingSteps(shown));
    try testing.expectEqual(@as(usize, 2), removingSteps(pressed));
    try testing.expectEqual(@as(usize, 0), removingSteps(section));
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.removing, baseOf(inner), true, false));

    // The removal of the element that was pressed ends that; with the audit on, no other step was skipped that had to.
    _ = try interfaces.Node.call_removeChild(page.html, pressed);
    try testing.expect(state.pointerdown_target.get() == null);
    _ = try interfaces.Node.call_removeChild(page.html, section);
    state.remove(entry.id);
    try testing.expectEqual(@as(usize, 2), removingSteps(shown));
}

test "a captured element is named too, and each designation still passes on when its element leaves" {
    // With the audit on, as in every Debug build: a step the dispatch skipped that had something to do fails here.
    var page: Page = .{};
    try page.open();
    defer page.close();
    const captured = try page.add(page.html, "p");
    var pointers: dom.pointer_capture.ActivePointers = .{};
    const pointer = dom.pointer_capture.activate(&pointers, 7, .touch) orelse return error.NoPointer;
    pointer.buttons_active = true;
    pointer.active_document = dom.pointer_capture.refOf(page.document);
    try dom.pointer_capture.setPointerCapture(&pointers, 7, captured, true, page.document, false);
    try testing.expect(baseOf(captured).child_facts.designated);

    const section = try page.add(page.html, "section");
    const hovered = try page.add(section, "p");
    const focused = try page.add(section, "input");
    const other = try page.add(section, "p");
    dom.pointer_states.set(page.document, .hovered, hovered);
    dom.focused_area.set(page.document, focused);
    _ = try interfaces.Node.call_removeChild(section, other);
    try testing.expectEqual(@as(?*Instance, hovered), dom.pointer_states.get(page.document, .hovered));
    try testing.expectEqual(focused, dom.focused_area.get(page.document).?.element);
    _ = try interfaces.Node.call_removeChild(section, focused);
    try testing.expect(dom.focused_area.get(page.document) == null);
    _ = try interfaces.Node.call_removeChild(section, hovered);
    // Its parent is under the pointer now, and what holds it passes it on in turn.
    try testing.expectEqual(@as(?*Instance, section), dom.pointer_states.get(page.document, .hovered));
    _ = try interfaces.Node.call_removeChild(page.html, section);
    try testing.expectEqual(@as(?*Instance, page.html), dom.pointer_states.get(page.document, .hovered));
}
