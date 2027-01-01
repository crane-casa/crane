//! HTML 4.16.3: the elements a Document's :hover and :active rest on.
//!
//! - `hovered`: the element the user designates with a pointing device
//!   ("designated by a pointing device", :hover);
//! - `pointed`: the element being actively pointed at - indicated while the
//!   pointing device is down (:active);
//! - `activated`: the element in a formal activation state - a button held
//!   by the keyboard's Space key until its keyup (:active).
//!
//! Each is the Document's state: Document keeps a weak link per state (an
//! element can be removed and freed while it is designated) and installs
//! the implementation once, at process start (its installHooks). Input
//! (src/html/user_input.zig) sets them; the :hover and :active pseudo-classes
//! (src/html/pseudo_classes.zig) read them. A reader gets an element only
//! while it is still in that document.
//!
//! An element that leaves the document hands its designations to the node
//! it was removed from, as Blink (Document::HoveredElementDetached,
//! Document::ActiveChainNodeDetached) and Gecko (EventStateManager::
//! ContentRemoved) move hover and active state to the removed element's
//! parent: `removingSteps`, which Document registers as removing steps.
//!
//! Spec: https://html.spec.whatwg.org/multipage/semantics-other.html#selector-hover
//!
//! lint-impls: hook for Document
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const Known = @import("hook.zig").Known;

pub const State = enum {
    /// Designated by a pointing device (:hover).
    hovered,
    /// Being actively pointed at (:active).
    pointed,
    /// In a formal activation state (:active).
    activated,
};

/// What Document supplies.
pub const Implementation = struct {
    /// `document`'s element for `state`, or null - also once the element it
    /// names has been freed.
    get: *const fn (document: *runtime.Instance, state: State) ?*runtime.Instance,
    /// Designate `element` (null: nothing) for `state` in `document`.
    set: *const fn (document: *runtime.Instance, state: State, element: ?*runtime.Instance) void,
    /// All three, in State order, in one read (the removing steps).
    get_all: *const fn (document: *runtime.Instance) [3]?*runtime.Instance,
    /// Not Document's: what the layout of a document hears of (`install`).
    moved: ?*const fn (document: *runtime.Instance, state: State, was: ?*runtime.Instance, is: ?*runtime.Instance) void = null,
    /// Nor this: what the pointer over `from` hears of its leaving the page, where `to` was around it.
    passed_on: ?*const fn (document: *runtime.Instance, from: *runtime.Instance, to: ?*runtime.Instance) void = null,
};

// process-wide: immutable function pointers Document installs once at process start (crane.Process); they read only the document they are given, so one serves every Browser and thread
var implementation: Known(Implementation) = .init(null);

/// Called by Document's installHooks, once, at process start (process_start.zig).
pub fn install(comptime impl: Implementation) void {
    implementation.install(comptime whole: {
        var whole = impl;
        // A pointer, since the tests below are linked without the style engine.
        whole.moved = &@import("style/designations.zig").pointed;
        whole.passed_on = &@import("html").still_pointer.passedOn;
        break :whole whole;
    });
}

/// `document`'s element for `state`, while it is still in `document`
/// (connected, with `document` its node document).
pub fn get(document: *runtime.Instance, state: State) ?*runtime.Instance {
    const impl = implementation.get() orelse return null;
    const element = impl.get(document, state) orelse return null;
    const node = instance_bridge.getNodeBase(element) orelse return null;
    if (!node.is_connected) return null;
    const owner = interfaces.Node.get_ownerDocument(element) catch return null;
    return if (owner == document) element else null;
}

/// `document`'s element for each state, in State order, wherever it is: one that is being removed is
/// in no document already, and designated still.
pub fn everyOf(document: *runtime.Instance) [3]?*runtime.Instance {
    const impl = implementation.get() orelse return @splat(null);
    return impl.get_all(document);
}

/// Designate `element` (null: nothing) for `state` in `document`. The one
/// way a pointer state names an element: the removing and moving steps below
/// pass a designation on through here too. The first element named sets the
/// document's designations_seen ([ruling ins653-16]; never cleared).
pub fn set(document: *runtime.Instance, state: State, element: ?*runtime.Instance) void {
    const impl = implementation.get() orelse return;
    if (element) |e| markDesignation(document, e);
    const moved = if (impl.moved != null and @import("style/designations.zig").isHeard(document)) impl.moved else null;
    const was = impl.get(document, state);
    impl.set(document, state, element);
    // The boxes that `:hover` and `:active` choose, and the styles, may be others now.
    if (moved) |tell| tell(document, state, was, element);
    if (impl.moved != null) @import("style/designations.zig").pointedOn(document, state, was != element);
    @import("update_the_rendering.zig").stateChanged(document);
}

/// `element` is named by a designation of `document`, or by a pointer capture, or was scrolled: what dom.focused_area,
/// dom.pointer_capture and dom.layout_source say too. NodeBase.DocumentBits.designations_seen on the document and
/// NodeBase.ChildFacts.designated on the element, neither ever cleared: the removal of a node with
/// neither bit, that holds no other, ends no designation (dom.node_steps).
pub fn markDesignation(document: *runtime.Instance, element: *runtime.Instance) void {
    const base = @import("node_base.zig").ofState(document.state);
    if (base.node_type == NodeBase.DOCUMENT_NODE) base.documentBits().designations_seen = true;
    if (instance_bridge.getNodeBase(element)) |node| node.child_facts.designated = true;
}

/// Whether a pointer state or the focused area ever named an element of
/// `node`'s node document: until one has, the removing and moving steps that
/// look designations up have none to find ([ruling ins653-16]). True when the
/// node names no live document, so the steps run as before.
pub fn designationsSeen(node: *const NodeBase) bool {
    const document = (if (node.node_type == NodeBase.DOCUMENT_NODE) @constCast(node) else node.documentBase()) orelse return true;
    return document.documentBits().designations_seen;
}

/// Removing steps (DOM 4.2.5), which Document registers: when the root of a
/// removed subtree leaves a document, each state designating an element in
/// that subtree passes to the parent it was removed from - its host, when
/// that parent is a shadow root; nothing, when it is the document.
pub fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    // The removal's root alone: its descendants still have their parents,
    // and a node removed from a tree no document holds changes nothing.
    if (node.parent_node != null or node.node_type != NodeBase.ELEMENT_NODE) return false;
    const parent = old_parent orelse return false;
    if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE) return false;
    if (!designationsSeen(parent)) return false;
    const impl = implementation.get() orelse return false;
    const document = documentOf(parent) orelse return false;
    // One read of the three states: removal is a hot path, and nearly
    // always nothing is designated.
    const designations = impl.get_all(document);
    var acted = false;
    for (designations, [_]State{ .hovered, .pointed, .activated }) |maybe, state| {
        const element = maybe orelse continue;
        const designated = instance_bridge.getNodeBase(element) orelse continue;
        if (!isShadowIncludingInclusiveDescendant(designated, node)) continue;
        const next = successor(parent);
        if (state == .hovered) if (impl.passed_on) |tell| tell(document, element, next);
        set(document, state, next);
        acted = true;
    }
    if (@import("pointer_capture.zig").removingSteps(document, node)) acted = true;
    if (@import("html").pointer_lock.removingSteps(document, node)) acted = true;
    return acted;
}

/// DOM moving steps (Document registers them), for the moved subtree's root:
/// the hovered designation in the moved subtree passes to the old parent,
/// as at a removal; :active's designations stay, as the focus does. (What is
/// around the old and the new place needs no word of it: a move makes every
/// style of the document again, style/invalidation.zig, GitHub #1109.)
///
/// A stated stand-in for a hit test Crane cannot do (no layout): the
/// browsers keep the hover chain through a move - Blink's atomic move skips
/// DetachLayoutTree, whose HoveredElementDetached and ActiveChainNodeDetached
/// a removal runs (core/dom/element.cc, ContainerNode::RemoveBetween) - and
/// re-hit-test at the next frame, so an element moved out from under the
/// pointer loses :hover and the active chain stays
/// (dom/nodes/moveBefore/hover-style-update.html, Chrome 157 and Firefox 159
/// 2/2). Crane designates :hover by element (the pointer's last target), so
/// the removal's answer - the old parent - stands in for that hit test.
pub fn movingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    // The move's root alone (its descendants get no old parent).
    const parent = old_parent orelse return false;
    if (node.node_type != NodeBase.ELEMENT_NODE) return false;
    if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE) return false;
    if (!designationsSeen(parent)) return false;
    const impl = implementation.get() orelse return false;
    const document = documentOf(parent) orelse return false;
    const element = impl.get(document, .hovered) orelse return false;
    const designated = instance_bridge.getNodeBase(element) orelse return false;
    if (!isShadowIncludingInclusiveDescendant(designated, node)) return false;
    const next = successor(parent);
    if (impl.passed_on) |tell| tell(document, element, next);
    set(document, .hovered, next);
    return true;
}

/// `node`'s node document - a document is its own - read from the node's own document word (lane
/// ins653 D7): the ownerDocument getter through the generated interface, which these steps
/// called for every removal from a connected parent, cost about 150 instructions. A document freed
/// under the node reads as none, as the getter's InvalidStateError did through `catch`.
fn documentOf(node: *NodeBase) ?*runtime.Instance {
    if (node.node_type == NodeBase.DOCUMENT_NODE) return node.registeredInstance();
    const document = node.documentInstance() orelse return null;
    if (!node.documentIsLive()) return null;
    return document;
}

/// The element a designation passes to when its element is removed from
/// `parent`: the parent element, or a shadow root's host.
fn successor(parent: *NodeBase) ?*runtime.Instance {
    const instance = parent.registeredInstance() orelse return null;
    if (parent.node_type == NodeBase.ELEMENT_NODE) return instance;
    if (instance.vtable == &interfaces.ShadowRoot.vtable) return interfaces.ShadowRoot.get_host(instance) catch null;
    return null;
}

/// Whether `node` is `ancestor` or below it, through shadow roots' hosts.
pub fn isShadowIncludingInclusiveDescendant(node: *NodeBase, ancestor: *NodeBase) bool {
    var current: ?*NodeBase = node;
    while (current) |n| {
        if (n == ancestor) return true;
        if (n.parent_node) |parent| {
            current = parent;
            continue;
        }
        // A shadow root: on to its host.
        const instance = n.registeredInstance() orelse return false;
        if (instance.vtable != &interfaces.ShadowRoot.vtable) return false;
        const host = interfaces.ShadowRoot.get_host(instance) catch return false;
        current = instance_bridge.getNodeBase(host);
    }
    return false;
}

test "without an installed implementation nothing is hovered or active" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation nothing reads the document.
    var document: runtime.Instance = undefined;
    try std.testing.expect(get(&document, .hovered) == null);
    try std.testing.expect(get(&document, .pointed) == null);
    set(&document, .activated, null);
    try std.testing.expect(get(&document, .activated) == null);
}

test "set forwards to the installed implementation" {
    const Record = struct {
        var last_state: ?State = null;
        var last_element: ?*runtime.Instance = null;
        fn get(_: *runtime.Instance, _: State) ?*runtime.Instance {
            return null;
        }
        fn set(_: *runtime.Instance, state: State, element: ?*runtime.Instance) void {
            last_state = state;
            last_element = element;
        }
        fn getAll(_: *runtime.Instance) [3]?*runtime.Instance {
            return .{ null, null, null };
        }
    };
    const override = implementation.overrideForTest(.{ .get = &Record.get, .set = &Record.set, .get_all = &Record.getAll });
    defer override.restore();
    var document: runtime.Instance = undefined;
    set(&document, .pointed, null);
    try std.testing.expect(Record.last_state.? == .pointed);
    try std.testing.expect(Record.last_element == null);
    // A designation the Document has lost (a freed element) reads as none.
    try std.testing.expect(get(&document, .pointed) == null);
}
