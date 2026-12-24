//! What a moved designation reaches in a document that has been laid out (GitHub #1053).
//!
//! An element is :hover, :active, :focus, :focus-within, :focus-visible, :target,
//! :popover-open, :modal or :fullscreen because something designates it: a pointing
//! device, the focus, the address, the top layer. No attribute and no child of it says so,
//! and no version of the tree moves with it. A style that read such a state is found stale
//! by its key when somebody reads the style. The layout keeps what it has read, and so was
//! told nothing: a menu that `.menu:hover > ul { display: block }` shows had no box, for a
//! script and for the next click, until something else of the element changed.
//!
//! The writers of the designations (dom.pointer_states, dom.focused_area,
//! dom.target_element, dom.top_layer, and html.focus for what :focus-visible asks besides)
//! say here what moves from where to where. The elements whose state changes are those
//! above the one that was designated, up to the first that is above the new one too, and the
//! new one's. For each, style.invalidation.Moving invalidates what the sheets reach from it
//! for that state and tells the layout, and does nothing for an element that no selector
//! reads the state of.
//!
//! The browsers walk the same two chains: Blink's Document::UpdateHoverActiveState
//! (old and new hover element to their common ancestor, core/dom/document.cc) and
//! Element::SetHasFocusWithinUpToAncestor (core/dom/element.cc), each element's
//! PseudoStateChanged with the pseudo-class' invalidation sets; WebKit's
//! Document::updateHoverActiveState with Style::PseudoClassChangeInvalidation; Gecko's
//! EventStateManager::UpdateAncestorState (dom/events/EventStateManager.cpp), whose
//! ElementState change RestyleManager compares with the selectors' state dependencies.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const NodeBase = @import("../node_base.zig").NodeBase;
const instance_bridge = @import("../instance_bridge.zig");
const invalidation = @import("invalidation.zig");
const layout_source = @import("../layout_source.zig");
const refcount = @import("../refcount.zig");
const retarget = @import("../retarget.zig");
const top_layer = @import("../top_layer.zig");
const pointer_states = @import("../pointer_states.zig");
const focused_area = @import("../focused_area.zig");
const flatTreeParentElement = @import("engine.zig").flatTreeParentElement;

const Instance = runtime.Instance;
const Moving = invalidation.Moving;

/// Whether anybody hears of a designation that moves in `document`.
pub fn isHeard(document: *Instance) bool {
    return laidOut(document) != null;
}

/// The own node of `document`, when its layout is kept.
fn laidOut(document: *Instance) ?*NodeBase {
    const node = instance_bridge.getNodeBase(document) orelse return null;
    if (node.node_type != NodeBase.DOCUMENT_NODE) return null;
    const counts = refcount.countsOfDocumentNode(node) orelse return null;
    return if (counts.version.layout_watch) node else null;
}

/// Where a designated element's state goes on to: an element above it, or null at the
/// last that has it.
const Above = *const fn (layer: ?*top_layer.State, element: *Instance) ?*Instance;

/// :hover and :active, which html/pseudo_classes.zig `userActionMatches` asks the other way
/// round: the flat tree's ancestors, up to the innermost popover or modal dialog (Selectors
/// 4, 9).
fn abovePointed(layer: ?*top_layer.State, element: *Instance) ?*Instance {
    if (layer) |top| if (top.find(element) != null or top.findModal(element) != null) return null;
    return flatTreeParentElement(element);
}

/// :focus-within (html/focus.zig `matchesFocusWithin`): the shadow-including ancestors, as
/// far, a customizable select's open picker among the bounds.
fn aboveFocused(layer: ?*top_layer.State, element: *Instance) ?*Instance {
    if (layer) |top| if (top.find(element) != null or top.findKind(element, true) != null or top.findModal(element) != null) return null;
    const node = instance_bridge.getNodeBase(element) orelse return null;
    return elementOf(node.parent_node orelse return null);
}

/// :focus and :focus-visible (`matchesFocus`): the hosts of the shadow trees it is in.
fn hostOf(_: ?*top_layer.State, element: *Instance) ?*Instance {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    const root = retarget.rootOf(node);
    if (!retarget.isShadowRoot(root)) return null;
    return (retarget.hostOf(root) orelse return null).registeredInstance();
}

/// Itself alone.
fn nothingAbove(_: ?*top_layer.State, _: *Instance) ?*Instance {
    return null;
}

fn height(from: ?*Instance, above: Above, layer: ?*top_layer.State) usize {
    var count: usize = 0;
    var at = from;
    while (at) |element| : (at = above(layer, element)) count += 1;
    return count;
}

/// `state` goes from `was` and what is above it to `is` and what is above that. What is
/// above both keeps it.
fn move(document: *Instance, base: *NodeBase, state: invalidation.Designation, was: ?*Instance, is: ?*Instance, above: Above) void {
    var moving = Moving.begin(base, state) orelse return;
    defer moving.end();
    const labels = state == .hover or state == .active;
    const layer = top_layer.ofDocument(document, false) catch null;
    var old, var new = .{ was, is };
    var old_height, var new_height = .{ height(was, above, layer), height(is, above, layer) };
    while (old != new) {
        const from_old = old_height >= new_height;
        const element = (if (from_old) old else new).?;
        if (from_old) {
            old = above(layer, element);
            old_height -= 1;
        } else {
            new = above(layer, element);
            new_height -= 1;
        }
        reach(&moving, element);
        // HTML 4.16.3: the labeled control of a label that has it has it too.
        if (labels and element.stateAs(interfaces.HTMLLabelElement.State) != null) {
            if (interfaces.HTMLLabelElement.get_control(element) catch null) |control| reach(&moving, control);
        }
    }
}

fn reach(moving: *Moving, element: *Instance) void {
    moving.reach(instance_bridge.getNodeBase(element) orelse return);
}

/// dom.pointer_states: `state` designated `was` in `document`, and designates `is`. `was` may have
/// left the document, and then has no box in it, nor has what left with it.
pub fn pointed(document: *Instance, state: pointer_states.State, was: ?*Instance, is: ?*Instance) void {
    if (was == is) return;
    const base = laidOut(document) orelse return;
    const designation: invalidation.Designation = if (state == .hovered) .hover else .active;
    const inside = if (was) |element| if (instance_bridge.getNodeBase(element)) |node| node.is_connected and node.getNodeDocument() == base else false else false;
    if (!inside) if (was) |element| if (isInLabel(element)) {
        // A label's control, which had the state from it, may be in the document still, and the
        // label no longer says which it is.
        var moving = Moving.begin(base, designation) orelse return;
        moving.everything();
        return moving.end();
    };
    // What the keyboard holds down is :active alone (`userActionMatches`).
    move(document, base, designation, if (inside) was else null, is, if (state == .activated) &nothingAbove else &abovePointed);
}

fn isInLabel(element: *Instance) bool {
    var at: ?*Instance = element;
    while (at) |each| : (at = flatTreeParentElement(each)) if (each.stateAs(interfaces.HTMLLabelElement.State) != null) return true;
    return false;
}

/// dom.focused_area: the focused area of `document` was `was`, and is `is`; null for its
/// viewport. The document in a frame has the focus while its container has, whatever is
/// designated in it (html.focus `designatedFocusedArea`).
pub fn focused(document: *Instance, was: ?*Instance, is: ?*Instance) void {
    if (was == is) return;
    if (laidOut(document)) |base| {
        move(document, base, .focus, was, is, &hostOf);
        move(document, base, .focus_visible, was, is, &hostOf);
        move(document, base, .focus_within, was, is, &aboveFocused);
    }
    if (was) |container| if (inner(container)) |its| focused(its.document, its.area, null);
    if (is) |container| if (inner(container)) |its| focused(its.document, null, its.area);
}

/// html.focus: the focused area of `document` was in a subtree that has left `parent`. What is above
/// that place is :focus-within no more, nor are the hosts of the shadow trees that it is in :focus.
pub fn focusedLeft(document: *Instance, parent: *NodeBase) void {
    const base = laidOut(document) orelse return;
    const outer = elementOf(parent) orelse return;
    move(document, base, .focus_within, outer, null, &aboveFocused);
    const host = if (retarget.isShadowRoot(parent)) outer else hostOf(null, outer);
    move(document, base, .focus, host, null, &hostOf);
    move(document, base, .focus_visible, host, null, &hostOf);
}

/// `node` when it is an element, and the host of a shadow root.
fn elementOf(node: *NodeBase) ?*Instance {
    if (node.node_type == NodeBase.ELEMENT_NODE) return node.registeredInstance();
    return if (retarget.isShadowRoot(node)) (retarget.hostOf(node) orelse return null).registeredInstance() else null;
}

const Inner = struct { document: *Instance, area: *Instance };

/// The document that is shown in `container`, and what is designated there.
fn inner(container: *Instance) ?Inner {
    if (@import("../navigables.zig").containerKind(container) == null) return null;
    const navigables = @import("../browser_state.zig").navigablesOf(container.ctx) orelse return null;
    const document: *Instance = for (navigables.contexts()) |context| {
        if (context.orphaned) continue;
        const owner = context.container orelse continue;
        if (@as(*Instance, @ptrCast(@alignCast(owner))) != container) continue;
        break @ptrCast(@alignCast(context.getActiveDocument() orelse return null));
    } else return null;
    const area = focused_area.get(document) orelse return null;
    return if (area.isLive()) .{ .document = document, .area = area.element } else null;
}

/// What :focus-visible asks besides the focus has moved for `element`, which has it in
/// `document` (html.focus: the last input was a key or a press, focus()'s focusVisible, a
/// document's designMode).
pub fn focusVisibleMoved(document: *Instance, element: *Instance) void {
    move(document, laidOut(document) orelse return, .focus_visible, element, null, &hostOf);
}

/// dom.target_element: the target element of `document` was `was`, and is `is`.
pub fn targeted(document: *Instance, was: ?*Instance, is: ?*Instance) void {
    if (was == is) return;
    move(document, laidOut(document) orelse return, .target, was, is, &nothingAbove);
}

/// dom.top_layer: `element` has come to the top layer of `document`, has left it, or is there
/// in another way: a popover that shows, a modal dialog, a fullscreen element. The layout
/// reads the element's style again, in which `overlay` is, whether a selector asks for the
/// state or not. The pointer's and the focus' states end at it now, or no more: those of what
/// is above it change where one of them is in it.
pub fn topLayerMoved(document: *Instance, element: *Instance) void {
    const base = laidOut(document) orelse return;
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (!node.is_connected or node.getNodeDocument() != base) return;
    layout_source.changedIn(base, element, .style);
    inline for (.{ .popover_open, .modal }) |state| move(document, base, state, element, null, &nothingAbove);
    // Fullscreen 5.1: the hosts of the shadow trees that it is in are :fullscreen too, and the
    // sheet that makes such an element fill the screen is no part of the document's.
    var host = hostOf(null, element);
    while (host) |each| : (host = hostOf(null, each)) layout_source.changedIn(base, each, .style);
    move(document, base, .fullscreen, element, null, &hostOf);
    inline for (.{ .{ .hovered, .hover }, .{ .pointed, .active } }) |pair| {
        if (pointer_states.get(document, pair[0])) |inside| if (isIn(inside, node)) {
            move(document, base, pair[1], flatTreeParentElement(element), null, &abovePointed);
        };
    }
    if (focused_area.get(document)) |area| if (area.isLive() and isIn(area.element, node)) {
        move(document, base, .focus_within, elementOf(node.parent_node orelse return), null, &aboveFocused);
    };
}

fn isIn(element: *Instance, ancestor: *NodeBase) bool {
    return pointer_states.isShadowIncludingInclusiveDescendant(instance_bridge.getNodeBase(element) orelse return false, ancestor);
}
