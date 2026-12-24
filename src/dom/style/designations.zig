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
//! the layout hears of it and of what the sheets reach from it.
//!
//! What the pointer moves it hears later, when it is asked for (`Unheard`): a click presses
//! an element and lets it go, and where the pointer is what it was, nothing has changed.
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
const Link = @import("../same_object.zig").Link;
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

/// What the pointer has moved in a document that is laid out, of which its layout has not
/// heard: it hears when it is asked for (`layoutAsks`), as it does of animations. A click
/// presses an element and lets it go, and the mouse crosses ten others on its way. Where
/// the pointer designates again what it did, no style is another, and least of all has
/// somebody to hear who waits for a change of a box (dom.update_the_rendering `look`;
/// GitHub #1090).
///
/// Blink, Gecko and WebKit mark the elements at each move, and leave it to the frame that
/// they ask for with it to find that nothing changed.
pub const Unheard = struct {
    /// The elements that came to a state since, or lost one, and which a selector may ask for it.
    moved: std.ArrayList(Moved) = .empty,
    /// What the pointer designated before the first of them (`pointers`).
    before: [state_count]u64 = @splat(0),
    /// The document's tree when the layout heard last, as it is told of it
    /// (refcount.layoutAsks): in another one, others are above the same element. Null when that
    /// is not to be compared: it has not heard yet, or a state ends at another place since
    /// (`topLayerMoved`).
    tree: ?u64 = null,

    const Moved = struct { state: Designation, element: Link };
    /// Past so many, the layout hears of each at once.
    const capacity = 256;

    pub fn deinit(self: *Unheard, allocator: std.mem.Allocator) void {
        self.moved.deinit(allocator);
    }

    /// `element` came to `state`, or lost it. False when there is no room for it.
    fn note(self: *Unheard, allocator: std.mem.Allocator, state: Designation, element: *Instance) bool {
        const link: Link = .to(element);
        for (self.moved.items) |known| if (known.state == state and known.element.instance == link.instance and known.element.generation == link.generation) return true;
        if (self.moved.items.len == capacity) return false;
        self.moved.append(allocator, .{ .state = state, .element = link }) catch return false;
        return true;
    }
};

const state_count = std.enums.values(pointer_states.State).len;

/// What the pointer designates in `document`, each state's as the keys of styles have it.
fn pointers(document: *Instance) [state_count]u64 {
    var keys: [state_count]u64 = undefined;
    for (std.enums.values(pointer_states.State), &keys) |state, *key| key.* = style_engine.designationKey(pointer_states.get(document, state));
    return keys;
}

/// The layout of `document`, whose engine is `engine`, is about to be asked for
/// (StyleEngine.layoutAsks): it hears of what the pointer moved since it was last. `tree` is
/// the document's tree now, as the layout is told of it.
pub fn layoutAsks(document: *Instance, engine: *StyleEngine, unheard: *Unheard, tree: u64) void {
    const same_tree = unheard.tree == tree;
    unheard.tree = tree;
    if (unheard.moved.items.len == 0) return;
    defer unheard.moved.clearRetainingCapacity();
    const base = documentNode(document) orelse return;
    const now = pointers(document);
    for (unheard.moved.items) |moved| {
        // Who has the state is what it was, where it has the same source and nothing around it moved.
        const by: []const pointer_states.State = if (moved.state == .hover) &.{.hovered} else &.{ .pointed, .activated };
        const same = same_tree and for (by) |state| {
            if (now[@backingInt(state)] != unheard.before[@backingInt(state)]) break false;
        } else true;
        if (!same and moved.element.isLive()) tell(base, engine, moved.state, moved.element.instance);
    }
}

/// The layout of the document whose own node is `base` hears that `element` came to `state`,
/// or lost it. The document itself stands for every element of it.
fn tell(base: *NodeBase, engine: *StyleEngine, state: Designation, element: *Instance) void {
    const reads = invalidation.StateReads.of(engine, state) orelse return;
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (node == base) return engine.layoutReadsAll();
    // One that has left the document has no box here.
    if (!node.is_connected or node.getNodeDocument() != base) return;
    if (!reads.tell(base, node)) engine.layoutReadsAll();
}

/// A state that moves in a document from some elements to others: `reach` for each of them.
const Moving = struct {
    base: *NodeBase,
    engine: *StyleEngine,
    state: Designation,
    reads: invalidation.StateReads,
    hears: Hears,
    /// The style of some element may be another for it.
    reached: bool = false,

    /// When the layout hears of the elements.
    const Hears = union(enum) { at_once, later: *Unheard, never };

    /// Null where no selector asks for `state`.
    fn begin(base: *NodeBase, engine: *StyleEngine, state: Designation, hears: Hears) ?Moving {
        const reads = invalidation.StateReads.of(engine, state) orelse return null;
        return .{ .base = base, .engine = engine, .state = state, .reads = reads, .hears = hears };
    }

    /// `element` has come to the state or lost it.
    fn reach(self: *Moving, element: *Instance) void {
        const node = instance_bridge.getNodeBase(element) orelse return;
        if (!node.is_connected or node.getNodeDocument() != self.base) return;
        if (self.reads.mayAsk(node)) self.hear(element);
    }

    /// What moved cannot be told element by element: every style of the document may be another.
    fn everything(self: *Moving) void {
        self.hear(self.base.registeredInstance() orelse return);
    }

    fn hear(self: *Moving, element: *Instance) void {
        self.reached = true;
        switch (self.hears) {
            .at_once => {},
            .later => |unheard| if (unheard.note(self.engine.allocator, self.state, element)) return,
            .never => return,
        }
        tell(self.base, self.engine, self.state, element);
    }
};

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

/// `state` goes from `was` and what is above it to `is` and what is above that, and the layout
/// of `document`, which is kept, hears of it. What is above both keeps the state.
fn move(document: *Instance, base: *NodeBase, state: Designation, was: ?*Instance, is: ?*Instance, above: Above) void {
    const engine = invalidation.engineOfNode(base) orelse return;
    var moving = Moving.begin(base, engine, state, .at_once) orelse return;
    walk(&moving, document, was, is, above);
    if (moving.reached) @import("../update_the_rendering.zig").changed(document);
}

fn walk(moving: *Moving, document: *Instance, was: ?*Instance, is: ?*Instance, above: Above) void {
    if (moving.reads.known == null) return moving.everything();
    const labels = moving.state == .hover or moving.state == .active;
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
    const hears: Moving.Hears = if (!isLaidOut(base)) .never else if (engine.unheard()) |unheard| .{ .later = unheard } else .at_once;
    if (hears == .later and hears.later.moved.items.len == 0) {
        hears.later.before = pointers(document);
        hears.later.before[@backingInt(state)] = style_engine.designationKey(was);
    }
    var moving = Moving.begin(base, engine, if (state == .hovered) .hover else .active, hears) orelse return engine.pointerUnread(state, was, is);
    const inside = if (was) |element| if (instance_bridge.getNodeBase(element)) |node| node.is_connected and node.getNodeDocument() == base else false else false;
    if (!inside and was != null and isInLabel(was.?)) {
        // A label's control, which had the state from it, may be in the document still, and the
        // label no longer says which it is.
        moving.everything();
    } else {
        // What the keyboard holds down is :active alone (`userActionMatches`).
        walk(&moving, document, if (inside) was else null, is, if (state == .activated) &nothingAbove else &abovePointed);
    }
    if (!moving.reached) engine.pointerUnread(state, was, is);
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
    if (was) |container| if (inner(container)) |its| crossed(its, its.area, null);
    if (is) |container| if (inner(container)) |its| crossed(its, null, its.area);
}

/// The focus has left the frame that shows the document of `its`, or has come to it.
fn crossed(its: Inner, was: ?*Instance, is: ?*Instance) void {
    if (invalidation.engineOfNode(documentNode(its.document) orelse return)) |engine| engine.focusCrossed(its.document);
    focused(its.document, was, is);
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
    // Where the pointer's states end is no longer what it was when the layout heard last.
    if ((invalidation.engineOfNode(base) orelse return).unheard()) |unheard| unheard.tree = null;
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
