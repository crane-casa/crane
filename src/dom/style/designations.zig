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
//! new one's. For each that a selector may ask for the state (style.invalidation.StateReads)
//! the layout hears of it and of what the sheets reach from it, when a rule for the state
//! sets more than colours, a shadow or an outline (painted.zig).
//!
//! No style is marked for it. A mark says that a style may be another, and whoever waits for
//! a change of the page would need an update to find that none is; the key says whether what
//! the style asked for has moved (GitHub #1090). A move that reaches nobody is taken out of
//! that comparison too (StyleEngine.pointerUnread).
//!
//! The browsers walk the same two chains: Blink's Document::UpdateHoverActiveState
//! (old and new hover element to their common ancestor, core/dom/document.cc) and
//! Element::SetHasFocusWithinUpToAncestor (core/dom/element.cc), each element's
//! PseudoStateChanged with the pseudo-class' invalidation sets; WebKit's
//! Document::updateHoverActiveState with Style::PseudoClassChangeInvalidation; Gecko's
//! EventStateManager::UpdateAncestorState (dom/events/EventStateManager.cpp), whose
//! ElementState change RestyleManager compares with the selectors' state dependencies.

const std = @import("std");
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
const style_engine = @import("engine.zig");
const flatTreeParentElement = style_engine.flatTreeParentElement;

const Instance = runtime.Instance;
const Designation = invalidation.Designation;
const StyleEngine = style_engine.StyleEngine;

/// Whether anybody hears of what the pointer designates in `document`: its layout, when it
/// is kept, or who compares it to know whether an update of the styles is due.
pub fn isHeard(document: *Instance) bool {
    const base = documentNode(document) orelse return false;
    if (isLaidOut(base)) return true;
    return (invalidation.engineOfNode(base) orelse return false).comparesDesignations();
}

/// A state designates another element of `document` now, whoever hears of it: what was proven of
/// a style before is not after (StyleEngine.designationMoved).
pub fn counted(document: *Instance) void {
    if (invalidation.engineOfNode(documentNode(document) orelse return)) |engine| engine.designationMoved();
}

/// The same where the state at `place` of a key (`singletonOf`) came from one element to another, or to none
/// (StyleEngine.designatesAnother).
pub fn movedOn(document: *Instance, place: usize) void {
    counted(document);
    if (invalidation.engineOfNode(documentNode(document) orelse return)) |engine| engine.designatesAnother(document, place);
}

/// The same of the pointer's `state`, which designates `another` element or the one that it did.
pub fn pointedOn(document: *Instance, state: pointer_states.State, another: bool) void {
    if (another) movedOn(document, style_engine.singletonOf(state)) else counted(document);
}

fn documentNode(document: *Instance) ?*NodeBase {
    const node = instance_bridge.getNodeBase(document) orelse return null;
    return if (node.node_type == NodeBase.DOCUMENT_NODE) node else null;
}

/// Whether the layout of the document whose own node is `base` is kept.
fn isLaidOut(base: *NodeBase) bool {
    return (refcount.countsOfDocumentNode(base) orelse return false).version.layout_watch;
}

/// The own node of `document`, when its layout is kept.
fn laidOut(document: *Instance) ?*NodeBase {
    const base = documentNode(document) orelse return null;
    return if (isLaidOut(base)) base else null;
}

/// A state that moves in a document from some elements to others: `reach` for each of them.
const Moving = struct {
    base: *NodeBase,
    engine: *StyleEngine,
    reads: invalidation.StateReads,
    /// The document's layout is kept, and hears of the elements: a rule that asks for the
    /// state sets more than what is painted (StateReads.movesBoxes).
    is_laid_out: bool,
    /// The style of some element may be another for it.
    reached: bool = false,

    /// Null where no selector asks for `state`.
    fn begin(base: *NodeBase, state: Designation) ?Moving {
        const engine = invalidation.engineOfNode(base) orelse return null;
        const reads = invalidation.StateReads.of(engine, state) orelse return null;
        return .{ .base = base, .engine = engine, .reads = reads, .is_laid_out = isLaidOut(base) and reads.movesBoxes() };
    }

    /// `element` has come to the state or lost it. One of another document, or of none, has no
    /// box here.
    fn reach(self: *Moving, element: *Instance) void {
        const node = instance_bridge.getNodeBase(element) orelse return;
        if (!node.is_connected or node.getNodeDocument() != self.base or !self.reads.mayAsk(node)) return;
        self.reached = true;
        if (self.is_laid_out and !self.reads.tell(self.base, node)) self.engine.layoutReadsAll();
    }

    /// What moved cannot be told element by element: every style of the document may be another.
    fn everything(self: *Moving) void {
        self.reached = true;
        if (self.is_laid_out) self.engine.layoutReadsAll();
    }
};

/// Where a designated element's state goes on to: an element above it, or null at the
/// last that has it.
const Above = *const fn (layer: ?*top_layer.State, element: *Instance) ?*Instance;

/// :hover and :active, for whoever matches them too (html/pseudo_classes.zig
/// `userActionMatches`): the flat tree's ancestors, up to the innermost popover or modal
/// dialog, which has the state (Selectors 4 section 9).
pub fn abovePointed(layer: ?*top_layer.State, element: *Instance) ?*Instance {
    if (layer) |top| if (top.find(element) != null or top.findModal(element) != null) return null;
    return flatTreeParentElement(element);
}

/// :focus-within (html/focus.zig `matchesFocusWithin`): the flat tree's ancestors, as far, a
/// customizable select's open picker among the bounds.
pub fn aboveFocused(layer: ?*top_layer.State, element: *Instance) ?*Instance {
    if (layer) |top| if (top.find(element) != null or top.findKind(element, true) != null or top.findModal(element) != null) return null;
    return flatTreeParentElement(element);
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

/// `state` goes from `was` and what is above it to `is` and what is above that, and the layout
/// of `document`, which is kept, hears of it. What is above both keeps the state.
fn move(document: *Instance, base: *NodeBase, state: Designation, was: ?*Instance, is: ?*Instance, above: Above) void {
    var moving = Moving.begin(base, state) orelse return;
    walk(&moving, document, state, was, is, above);
    if (moving.reached) @import("../update_the_rendering.zig").stateChanged(document);
}

fn walk(moving: *Moving, document: *Instance, state: Designation, was: ?*Instance, is: ?*Instance, above: Above) void {
    if (moving.reads.known == null) return moving.everything();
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
        moving.reach(element);
        // HTML 4.16.3: the labeled control of a label that has it has it too.
        if (labels and element.stateAs(interfaces.HTMLLabelElement.State) != null) {
            if (interfaces.HTMLLabelElement.get_control(element) catch null) |control| moving.reach(control);
        }
    }
}

/// dom.pointer_states: `state` designated `was` in `document`, and designates `is`. `was` may have
/// left the document, and then has no box in it, nor has what left with it.
pub fn pointed(document: *Instance, state: pointer_states.State, was: ?*Instance, is: ?*Instance) void {
    if (was == is) return;
    const base = documentNode(document) orelse return;
    const engine = invalidation.engineOfNode(base) orelse return;
    const designation: Designation = if (state == .hovered) .hover else .active;
    const place = style_engine.singletonOf(state);
    const was_key = engine.keyOf(place, was);
    engine.designatesAnother(document, place);
    var moving = Moving.begin(base, designation) orelse return engine.pointerUnread(place, was_key, is);
    const inside = if (was) |element| if (instance_bridge.getNodeBase(element)) |node| node.is_connected and node.getNodeDocument() == base else false else false;
    if (!inside and was != null and isInLabel(was.?)) {
        // A label's control, which had the state from it, may be in the document still, and the
        // label no longer says which it is.
        moving.everything();
    } else {
        // What the keyboard holds down is :active alone (`userActionMatches`).
        walk(&moving, document, designation, if (inside) was else null, is, if (state == .activated) &nothingAbove else &abovePointed);
    }
    if (!moving.reached) engine.pointerUnread(place, was_key, is);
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
    movedOn(document, style_engine.focus_place);
    if (laidOut(document)) |base| {
        move(document, base, .focus, was, is, &hostOf);
        move(document, base, .focus_visible, was, is, &hostOf);
        move(document, base, .focus_within, was, is, &aboveFocused);
    }
    @import("html").relevant_contents.heed(document);
    if (was) |container| if (inner(container)) |its| crossed(its, its.area, null);
    if (is) |container| if (inner(container)) |its| crossed(its, null, its.area);
}

/// The focus has left the frame that shows the document of `its`, or has come to it. What is
/// designated there is what it was, and is :focus now, or is no more; what comes to be designated
/// there next is :focus too, or is not, so this is told of a frame that has nothing as well.
fn crossed(its: Inner, was: ?*Instance, is: ?*Instance) void {
    @import("html").focus.focusCrossed(its.document);
    focused(its.document, was, is);
}

/// html.focus: the focused area of `document` was in a subtree that has left `parent`. What is above
/// that place is :focus-within no more, nor are the hosts of the shadow trees that it is in :focus.
pub fn focusedLeft(document: *Instance, parent: *NodeBase) void {
    counted(document);
    const base = laidOut(document) orelse return;
    const outer = elementOf(parent) orelse return;
    move(document, base, .focus_within, outer, null, &aboveFocused);
    const host = if (retarget.isShadowRoot(parent)) outer else hostOf(null, outer);
    move(document, base, .focus, host, null, &hostOf);
    move(document, base, .focus_visible, host, null, &hostOf);
}

/// `node` has come to `slot`, or has left it (engine.SlotChange): what the pointer designates in
/// it is what it was, and the elements around the slot have the state with it, or no more
/// (GitHub #1142). A removal says it here before the designation goes on to another element.
pub fn slotMoved(base: *NodeBase, slot: *NodeBase, node: *NodeBase) void {
    focusInSlotMoved(base, node);
    if (!base.documentBits().designations_seen or !mayHoldDesignated(node)) return;
    const document = base.registeredInstance() orelse return;
    for (pointer_states.everyOf(document), std.enums.values(pointer_states.State)) |maybe, state| {
        if (!comesUpTo(maybe orelse continue, node)) continue;
        waysMoved(document, style_engine.singletonOf(state));
        // (What the keyboard holds down is :active alone.)
        const designation: Designation = if (state == .hovered) .hover else if (state == .pointed) .active else continue;
        var moving = Moving.begin(base, designation) orelse continue;
        // A slot that has left the document does not say any more what was around it.
        if (slot.is_connected) walk(&moving, document, designation, slot.registeredInstance(), null, &abovePointed) else moving.everything();
    }
}

/// The same for `:focus-within`, whose elements are few.
fn focusInSlotMoved(base: *NodeBase, node: *NodeBase) void {
    if (node.node_type != NodeBase.ELEMENT_NODE) return;
    const document = base.registeredInstance() orelse return;
    const area = focused_area.get(document) orelse return;
    if (!area.isLive() or !comesUpTo(area.element, node)) return;
    waysMoved(document, style_engine.focus_place);
    var moving = Moving.begin(base, .focus_within) orelse return;
    moving.everything();
}

/// Nearly every node that a slot gets has no element that was ever designated in it.
fn mayHoldDesignated(node: *const NodeBase) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and (node.child_facts.designated or node.firstChild() != null or node.is_shadow_host);
}

/// What is above an element that the state at `place` of a key designates is something else, and the element is not.
fn waysMoved(document: *Instance, place: usize) void {
    counted(document);
    const engine = invalidation.engineOfNode(documentNode(document) orelse return) orelse return;
    engine.designationWaysMoved(place);
    @import("../update_the_rendering.zig").stateChanged(document);
}

/// Whether the pointer's states go up from `element`, which may have left the document with
/// `node`, to `node`, but for the top layer.
fn comesUpTo(element: *Instance, node: *NodeBase) bool {
    var at: ?*Instance = element;
    while (at) |each| : (at = flatTreeParentElement(each)) if (instance_bridge.getNodeBase(each) == node) return true;
    return false;
}

/// `node` when it is an element, and the host of a shadow root.
fn elementOf(node: *NodeBase) ?*Instance {
    if (node.node_type == NodeBase.ELEMENT_NODE) return node.registeredInstance();
    return if (retarget.isShadowRoot(node)) (retarget.hostOf(node) orelse return null).registeredInstance() else null;
}

/// `area`: null for its viewport.
const Inner = struct { document: *Instance, area: ?*Instance };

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
    const area = focused_area.get(document);
    return .{ .document = document, .area = if (area != null and area.?.isLive()) area.?.element else null };
}

/// What :focus-visible asks besides the focus has moved for `element`, which has it in
/// `document` (html.focus: the last input was a key or a press, focus()'s focusVisible, a
/// document's designMode).
pub fn focusVisibleMoved(document: *Instance, element: *Instance) void {
    counted(document);
    move(document, laidOut(document) orelse return, .focus_visible, element, null, &hostOf);
}

/// dom.target_element: the target element of `document` was `was`, and is `is`.
pub fn targeted(document: *Instance, was: ?*Instance, is: ?*Instance) void {
    if (was == is) return;
    movedOn(document, style_engine.target_place);
    move(document, laidOut(document) orelse return, .target, was, is, &nothingAbove);
}

/// dom.top_layer: `element` has come to the top layer of `document`, has left it, or is there
/// in another way: a popover that shows, a modal dialog, a fullscreen element. The layout
/// reads the element's style again, in which `overlay` is, whether a selector asks for the
/// state or not. The pointer's and the focus' states end at it now, or no more: those of what
/// is above it change where one of them is in it.
pub fn topLayerMoved(document: *Instance, element: *Instance) void {
    counted(document);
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
