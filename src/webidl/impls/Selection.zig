//! Implementation for Selection interface
//!
//! Spec: https://w3c.github.io/selection-api/#selection-interface
//! Selection API
//!
//! A Selection object represents the range of text selected by the user or
//! the current position of the caret. Each document has an associated Selection.
//! The selection holds a reference to a single range that can be accessed via
//! getRangeAt(0).
//!
//! Selection has an anchor (start point) and focus (end point). The anchor is
//! where the selection started, and the focus is where it ends. They can be in
//! either order depending on the direction of selection.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const infra = @import("infra");
const Selection = interfaces.Selection;
const dom = @import("dom");
const boundary_points = dom.boundary_points;
const Link = @import("dom").same_object.Link;
const page_lines = @import("html").page_lines;
const caret_sides = @import("html").caret_sides;

const engine = @import("engine");

// Import interfaces for calling spec methods (per Golden Rule #13: impls call interfaces, not other impls)
const Range = interfaces.Range;
const AbstractRange = interfaces.AbstractRange;

pub const State = Selection.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    InvalidNodeTypeError,
    NotFoundError,
    IndexSizeError,
    OutOfMemory,
};

/// Selection direction constants
pub const Direction = enum {
    none, // No direction (collapsed)
    forward, // Anchor before focus
    backward, // Focus before anchor
};

/// Selection type constants (per spec)
pub const SelectionType = enum {
    none, // No selection
    caret, // Collapsed selection (cursor)
    range, // Range selection
};

/// A Selection's live Range is the source of its boundary points. Keeping
/// separate anchor/focus copies loses Range setters and DOM mutation updates.
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// The direction of selection
    direction: Direction = .none,

    /// The associated live range (null only for an empty selection)
    /// Per spec, most browsers only support a single range per selection
    /// Written only by `take`, which keeps it, and `end`.
    ///
    /// Kept while it is this selection's range by an edge from the
    /// selection's wrapper (engine.traceChildChecked, member "range"). addRange()
    /// step 3: "Set this's range to range by a strong reference (not by making
    /// a copy)" - script need not keep it (`getSelection().addRange(
    /// document.createRange())`), and getRangeAt(0) must still return that
    /// object after a collection. A bare pointer let the collector free the
    /// Range under the selection. Blink: SelectionEditor::Trace visits
    /// cached_range_. The selection's own wrapper lives as long as the
    /// selection: its document keeps it (Document's `selection_kept`).
    ///
    /// Read only through `liveRange`: the edge keeps the Range from the
    /// collector, not from the end of its own realm.
    range: ?*runtime.Instance = null,
    /// The range's slab generation when it became this selection's range:
    /// `liveRange`'s teardown net.
    range_generation: u64 = 0,

    /// The range that the user has, where an end of it is in a shadow tree (GitHub #1294). `range` is the page's, and stands at the outermost
    /// host then: what a tree holds is its own, and a closed one keeps it from the page (Blink's DomSelection::ShadowAdjustedNode, WebKit's
    /// DOMSelection::shadowAdjustedNode; Firefox names the nodes). The engine goes by this one (`rangeOfUser`; src/dom/selection.zig). Kept as
    /// `range` is, by an edge, and dropped when the selection is another one.
    within: ?*runtime.Instance = null,
    within_generation: u64 = 0,

    /// The document this selection belongs to. Its generation is only the
    /// teardown safety net.
    document: ?Link = null,
    /// What keeps that document: one counted reference, taken in
    /// `bindDocument` and named to the collector (`traceHeldNodes`; GitHub
    /// #785). The document's wrapper keeps the selection's, so the two go
    /// together.
    document_hold: dom.node_holds.RefHold = .{},

    /// The text control that the user agent took the selection into
    /// (dom.selection.enterControl), while no other range was given to it
    /// since: the range is then the point before that control. Its
    /// generation tells whether it is still the control.
    control: ?Link = null,

    /// The document's has-scheduled-selectionchange-event flag. Its unique
    /// Selection owns it; input/textarea flags belong to those controls.
    selectionchange_scheduled: bool = false,

    /// The form of the Position the last modify() left the focus at
    /// (visible_position.FocusForm), with the selection as that modify left
    /// it: the next modify starts from that Position while the selection is
    /// still the same - Blink's selection keeps a Position, not only its
    /// DOM boundary point (SelectionInDOMTree). Compared, never followed:
    /// the snapshot's nodes are only told apart from the live ones.
    modify_focus: ?ModifiedFocus = null,
    /// ... and what the last move by lines began from, for a user's: it is made, taken back for `selectstart`,
    /// and made again (user_input.zig `moveSelectionByKey`).
    modify_start: ?ModifiedFocus = null,

    /// The inline formatting contexts modify() has laid out, kept for its
    /// next call while nothing they read has changed
    /// (visible_position.Cache; Blink keeps a block's InlineNodeData).
    /// Its nodes are followed only while the document's DOM tree version
    /// is the one they were laid out under. Owned here, freed in deinit.
    visible_positions: @import("html").execcommand.visible_position.Cache,

    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{
            .allocator = allocator,
            .visible_positions = .init(allocator),
        };
    }

    /// VTable.trace_held_nodes: what the selection's wrapper keeps, its
    /// document. (Its range is kept by an edge: a range is no node.)
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = getInternal(instance) orelse return;
        internal.document_hold.trace(tracer);
    }

    pub fn deinit(self: *InternalState, selection: *runtime.Instance) void {
        if (liveRange(self)) |range| dom.selection.associateRange(range, selection, false);
        if (liveWithin(self)) |range| dom.selection.associateRange(range, selection, false);
        self.within = null;
        // Don't free the range - its wrapper owns it. The edge to it goes
        // with this selection's wrapper; nothing to end here, which may run
        // while the collector does (engine.forgetTracedChild must not).
        self.range = null;
        self.range_generation = 0;
        self.document = null;
        self.document_hold.release();
        // Memory only: nothing kept is followed here.
        self.visible_positions.deinit();
    }

    /// Make `range` the range of `selection` (whose state this is), keeping it while it is one (see `range`): the page's, which is shown it.
    fn setRange(self: *InternalState, selection: *runtime.Instance, range: *runtime.Instance, direction: Direction) !void {
        const before = snapshot(self);
        try self.take(selection, .range, range);
        self.end(selection, .within);
        self.setDirection(selection, direction, before);
    }

    /// ... and the user's, or the engine's for him: with an end in a shadow tree it is his alone, and the page has the host's place.
    fn setRangeOfUser(self: *InternalState, selection: *runtime.Instance, range: *runtime.Instance, direction: Direction) !void {
        const ends = dom.range_boundaries.of(range) orelse return;
        const start = placeInDocument(ends.start_container, ends.start_offset);
        const last = placeInDocument(ends.end_container, ends.end_offset);
        if (start.node == ends.start_container and last.node == ends.end_container) return self.setRange(selection, range, direction);
        const generation = runtime.SlabAllocator.generationOf(range);
        errdefer range.releaseIfUnwrapped(generation);
        const shown = try newRange(selection, start.node, start.offset, last.node, last.offset);
        const before = snapshot(self);
        try self.take(selection, .range, shown);
        self.take(selection, .within, range) catch |err| {
            self.end(selection, .within);
            return err;
        };
        self.setDirection(selection, direction, before);
    }

    /// ... and take both away.
    fn clear(self: *InternalState, selection: *runtime.Instance) void {
        const before = snapshot(self);
        self.end(selection, .range);
        self.end(selection, .within);
        self.setDirection(selection, .none, before);
    }

    fn setDirection(self: *InternalState, selection: *runtime.Instance, direction: Direction, before: Snapshot) void {
        self.direction = direction;
        self.control = null;
        if (!std.meta.eql(before, snapshot(self))) scheduleSelectionchange(selection) catch {};
    }

    /// Keep `range` as `which` of the two. On an error, which is that it could not be kept, the selection has what it had, and a range that
    /// script has not seen, which nothing else keeps, is freed.
    fn take(self: *InternalState, selection: *runtime.Instance, comptime which: Which, range: *runtime.Instance) !void {
        if (self.live(which) == range) return;
        const generation = runtime.SlabAllocator.generationOf(range);
        engine.traceChildChecked(selection, range, which.slot()) catch |err| {
            range.releaseIfUnwrapped(generation);
            return err;
        };
        self.dissociate(selection, which);
        @field(self, @tagName(which)) = range;
        @field(self, @tagName(which) ++ "_generation") = generation;
        dom.selection.associateRange(range, selection, true);
    }

    fn end(self: *InternalState, selection: *runtime.Instance, comptime which: Which) void {
        if (@field(self, @tagName(which)) == null) return;
        self.dissociate(selection, which);
        @field(self, @tagName(which)) = null;
        @field(self, @tagName(which) ++ "_generation") = 0;
        engine.forgetTracedChild(selection, which.slot());
    }

    /// The range that is `which` now is told of no more, unless it is the other one too. (One that was freed under the selection is none: its
    /// slot may hold another object.)
    fn dissociate(self: *InternalState, selection: *runtime.Instance, comptime which: Which) void {
        const old = self.live(which) orelse return;
        if (self.live(if (which == .range) .within else .range) != old) dom.selection.associateRange(old, selection, false);
    }

    fn live(self: *const InternalState, comptime which: Which) ?*runtime.Instance {
        return if (which == .range) liveRange(self) else liveWithin(self);
    }

    /// The two ranges a selection may have: `range` and `within`.
    const Which = enum {
        range,
        within,

        fn slot(comptime self: Which) engine.TracedSlot {
            return if (self == .range) range_slot else within_slot;
        }
    };
};

/// The members that a selection keeps its two ranges in (engine.traceChildChecked).
const range_slot: engine.TracedSlot = .{ .name = "range" };
const within_slot: engine.TracedSlot = .{ .name = "within" };

/// The selection's range: null when it has none, or when the Range was freed
/// under it. Every reader goes through this, so a dead range reads as an
/// empty selection ("the selection is empty"), never as the freed Range.
///
/// The traced edge keeps the Range from the collector, but not past the end
/// of the Range's own realm: a Range made by a frame's constructor
/// (`new frame.contentWindow.Range()`), moved into this document by setStart
/// and added here, belongs to the frame's wrapper cache, and the frame's
/// realm's end frees what that cache holds. While the page lives that end
/// waits: a removed or navigated frame's realm is only detached, and the
/// Range's wrapper - kept by this edge - keeps it (crane/sf2-selection-frame-
/// realm-range.html). It comes with the page's end, which ends a frame's
/// realm before its parent's, and whenever a realm ends without detaching;
/// tests/html/selection_range_realm_end_test.zig ends it under a live
/// selection. So this is a teardown net, not the behaviour: Blink's
/// SelectionEditor traces cached_range_, and nothing frees it first.
fn liveRange(internal: *const InternalState) ?*runtime.Instance {
    const range = internal.range orelse return null;
    if (runtime.SlabAllocator.generationOf(range) != internal.range_generation) return null;
    return range;
}

/// `InternalState.within`, as `liveRange` reads `range`.
fn liveWithin(internal: *const InternalState) ?*runtime.Instance {
    const range = internal.within orelse return null;
    if (runtime.SlabAllocator.generationOf(range) != internal.within_generation) return null;
    return range;
}

/// ... with its ends, while it is in the document.
fn endsWithin(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    return inDocument(internal, dom.range_boundaries.of(liveWithin(internal) orelse return null));
}

/// The range that the engine goes by: what the user has in a shadow tree, and else the page's.
fn rangeOfUser(internal: *const InternalState) ?*runtime.Instance {
    return if (endsWithin(internal) != null) internal.within else liveRange(internal);
}

/// Whose the next range is that an operation makes of the one there is: the user's stays his.
fn whose(internal: *const InternalState) Whose {
    return if (endsWithin(internal) != null) .users else .pages;
}

const Whose = enum { pages, users };

/// The point of the document's own tree that stands for (`node`, `offset`): that, or where the outermost host around it is.
fn placeInDocument(node: *runtime.Instance, offset: u32) PositionResult {
    var place: PositionResult = .{ .node = node, .offset = offset };
    while (true) {
        const root = getRoot(place.node);
        if (root.stateAs(interfaces.ShadowRoot.State) == null) return place;
        const host = interfaces.ShadowRoot.get_host(root) catch return place;
        const parent = parentNode(host) orelse return place;
        place = .{ .node = parent, .offset = getChildIndex(parent, host) };
    }
}

/// This Selection's state, or null when `instance` is not a Selection: the
/// brand check, as ProcessingInstruction's and HTMLLinkElement's (lane crash1
/// b2, the SAFETY item of perf3 D1). dom.selection's steps take the selection a
/// range names (Range's `selection` link) and the document's. The unchecked
/// cast this replaces (InternalStateAccessor: `instance.getState(State)`) read
/// another type's State at this one's `own._internal` offset as a pointer.
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);

    // Initialize internal state
    const state = instance.getState(StateType);
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = InternalState.init(allocator);
    state.own._internal = internal;

    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.deinit(instance);

        // Return the block itself, not just what it points to.
        // `internal.deinit()` releases the strings and lists the state
        // OWNS; without this the state struct stays allocated for the
        // life of the process - measured at 208 bytes per discarded
        // element across the impls still doing it this way.
        runtime.arenaOf(instance).destroy(InternalState, internal);
        state.own._internal = null;
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Install the association hook once, at process startup.
pub fn installHooks() void {
    dom.selection.install(.{ .bind_document = &bindDocument, .range_mutated = &rangeMutated, .schedule_change = &scheduleSelectionchange, .enter_control = &enterControl, .caret_of = &caretOf, .take_caret = &takeCaret, .operations = .{
        .range_of = &rangeForEngine,
        .ends_of = &endsForEngine,
        .collapse = &collapseForUser,
        .extend = &extendForUser,
        .set_ends = &setEndsForUser,
        .select_children = &selectChildrenForUser,
        .collapse_to = &collapseToForUser,
        .take_range = &takeRangeForUser,
        .modify = &modifyForUser,
    } });
}

// What the engine asks and sets (dom.selection.Operations): the ends are where they are, and what it sets is the user's.

fn rangeForEngine(selection: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(selection) orelse return null;
    return if (visibleBoundaries(internal) != null) rangeOfUser(internal) else null;
}

fn endsForEngine(selection: *runtime.Instance) ?dom.selection.Ends {
    const internal = getInternal(selection) orelse return null;
    const b = visibleBoundaries(internal) orelse return null;
    const start: dom.selection.End = .{ .node = b.start_container, .offset = b.start_offset };
    const end: dom.selection.End = .{ .node = b.end_container, .offset = b.end_offset };
    return if (internal.direction == .backward) .{ .anchor = end, .focus = start } else .{ .anchor = start, .focus = end };
}

fn collapseForUser(selection: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!void {
    return collapseAs(selection, node, offset, .users);
}

fn extendForUser(selection: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!void {
    return extendAs(selection, node, offset, .users);
}

fn setEndsForUser(selection: *runtime.Instance, anchor: dom.selection.End, focus: dom.selection.End) anyerror!void {
    return setEndsAs(selection, anchor.node, anchor.offset, focus.node, focus.offset, .users);
}

fn selectChildrenForUser(selection: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    return selectChildrenAs(selection, node, .users);
}

fn collapseToForUser(selection: *runtime.Instance, side: dom.selection.Side) anyerror!void {
    return collapseToAs(selection, side, .users);
}

fn takeRangeForUser(selection: *runtime.Instance, range: *runtime.Instance) anyerror!void {
    return addRangeAs(selection, range, .users);
}

fn modifyForUser(selection: *runtime.Instance, is_extend: bool, heading: dom.selection.Heading, granularity: []const u8) anyerror!void {
    return modifyAs(selection, is_extend, heading, granularity, .users);
}

fn put(internal: *InternalState, selection: *runtime.Instance, range: *runtime.Instance, direction: Direction, who: Whose) !void {
    switch (who) {
        .pages => try internal.setRange(selection, range, direction),
        .users => try internal.setRangeOfUser(selection, range, direction),
    }
}

/// Behind the last step of a method that selects `range`: the focus follows a page's script into an editable part of the page, as it does in
/// the browsers and as for collapse(). A user's selection has had the focus already. Its listeners may replace the selection or navigate.
fn focusFollows(range: *runtime.Instance, who: Whose) void {
    if (who == .pages) @import("html").focus.focusSelectionRange(range);
}

/// dom.selection.enterControl: Blink's DOMSelection reports a selection in a
/// control's own tree at its host (ShadowAdjustedNode, ShadowAdjustedOffset),
/// Gecko collapses the document's selection there (bug 2032191).
fn enterControl(selection: *runtime.Instance, control: *runtime.Instance) anyerror!void {
    const internal = getInternal(selection) orelse return;
    if (isIn(internal, control)) return;
    const parent = parentNode(control) orelse return;
    const index = DomTree.index(control);
    try internal.setRangeOfUser(selection, try newRange(selection, parent, index, parent, index), .none);
    internal.control = Link.to(control);
}

/// Whether the selection is in the text control `control` since `enterControl`: nobody gave it
/// another range, nor moved an end of that one. What comes and goes beside the control moves it.
fn isIn(internal: *const InternalState, control: *runtime.Instance) bool {
    const link = internal.control orelse return false;
    if (!link.isLive() or link.instance != control) return false;
    const b = boundaries(internal) orelse return false;
    return b.start_container == b.end_container and b.start_offset == b.end_offset and b.start_container == parentNode(control);
}

fn rangeMutated(selection: *runtime.Instance, range: *runtime.Instance, containers_changed: bool, by: dom.selection.ChangedBy) void {
    const internal = getInternal(selection) orelse return;
    if (liveWithin(internal) == range) return scheduleSelectionchange(selection) catch {};
    if (liveRange(internal) != range) return;
    const b = dom.range_boundaries.of(range) orelse return;
    // The page has given the range that it was shown other ends: that one is what is selected now.
    if (by == .range) internal.end(selection, .within);
    // An offset-only setter cannot change its container's document. Adoption
    // separately updates Range ownership; offset changes still queue an event.
    if (containers_changed and (!isInDocument(internal, b.start_container) or !isInDocument(internal, b.end_container))) {
        // Browsers dissociate a live Range that leaves the document; moving
        // it back does not restore the selection (codex-selection Q17).
        // Blink Range::RemoveFromSelectionIfInDifferentRoot (core/dom/range.cc),
        // Gecko nsRange::NotifySelectionListenersAfterRangeSet (dom/base/nsRange.cpp),
        // WebKit Range::updateAssociatedSelection/updateDocument (WebCore/dom/Range.cpp).
        return internal.clear(selection);
    }
    scheduleSelectionchange(selection) catch {};
}

fn bindDocument(selection: *runtime.Instance, document: *runtime.Instance) void {
    const internal = getInternal(selection) orelse return;
    if (internal.document) |link| if (link.isLive() and link.instance == document) return;
    // Document has wrapped the Selection through KeptChild.handOut first.
    internal.document = Link.to(document);
    internal.document_hold.set(document);
}

fn associatedDocument(internal: *const InternalState) ?*runtime.Instance {
    const link = internal.document orelse return null;
    return if (link.isLive()) link.instance else null;
}

/// Read the live range instead of a second copy of its boundary points. The engine's (`rangeOfUser`).
fn boundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    return dom.range_boundaries.of(rangeOfUser(internal) orelse return null);
}

/// ... in the document.
fn visibleBoundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    return inDocument(internal, boundaries(internal));
}

/// Those that the page is shown: where the host is now that what the user has is in, and of a range that the page put into a shadow tree
/// itself, there.
fn pageBoundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    const ends = endsWithin(internal) orelse return inDocument(internal, dom.range_boundaries.of(liveRange(internal) orelse return null));
    const start = placeInDocument(ends.start_container, ends.start_offset);
    const end = placeInDocument(ends.end_container, ends.end_offset);
    return .{ .start_container = start.node, .start_offset = start.offset, .end_container = end.node, .end_offset = end.offset };
}

fn inDocument(internal: *const InternalState, ends: ?dom.range_boundaries.Boundaries) ?dom.range_boundaries.Boundaries {
    const b = ends orelse return null;
    // Browser rule: expose same-root shadow endpoints. The cached spec says
    // null outside the document tree, but Chrome/Firefox pass 24/24 cases in
    // selection-at-nodes-not-part-of-flattened-tree.html (Safari 13/24),
    // WPT cc74d2669f, runs 6218298311311360/4877098740350976/5164107446878208.
    // Blink core/editing/dom_selection.cc anchorNode reads the cached Range.
    if (!isInDocument(internal, b.start_container) or !isInDocument(internal, b.end_container)) return null;
    return b;
}

// =============================================================================
// Getters
// =============================================================================

/// Selection API - anchorNode getter
/// Returns the Node in which the selection begins.
/// Returns null if the selection is empty.
pub fn get_anchorNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = pageBoundaries(internal) orelse return null;
    return if (internal.direction == .backward) b.end_container else b.start_container;
}

/// Selection API - anchorOffset getter
/// Returns the offset within the anchor node where the selection begins.
/// Returns 0 if the selection is empty.
pub fn get_anchorOffset(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = pageBoundaries(internal) orelse return 0;
    return if (internal.direction == .backward) b.end_offset else b.start_offset;
}

/// Selection API - focusNode getter
/// Returns the Node in which the selection ends.
/// Returns null if the selection is empty.
pub fn get_focusNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = pageBoundaries(internal) orelse return null;
    return if (internal.direction == .backward) b.start_container else b.end_container;
}

/// Selection API - focusOffset getter
/// Returns the offset within the focus node where the selection ends.
/// Returns 0 if the selection is empty.
pub fn get_focusOffset(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = pageBoundaries(internal) orelse return 0;
    return if (internal.direction == .backward) b.start_offset else b.end_offset;
}

/// Selection API - isCollapsed getter
/// Returns true if the selection is collapsed (anchor equals focus).
/// A collapsed selection is also known as a caret.
pub fn get_isCollapsed(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (endsWithin(internal) != null) return isCollapsed(pageBoundaries(internal) orelse return true);
    return isCollapsed(dom.range_boundaries.of(liveRange(internal) orelse return true) orelse return true);
}

fn isCollapsed(b: dom.range_boundaries.Boundaries) bool {
    return b.start_container == b.end_container and b.start_offset == b.end_offset;
}

/// Selection API - rangeCount getter
/// Returns the number of ranges in the selection.
/// Per spec, this is typically 0 or 1 (most browsers only support single range).
pub fn get_rangeCount(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return if (pageBoundaries(internal) != null) 1 else 0;
}

/// Selection API - type getter
/// Returns the type of selection: "None", "Caret", or "Range"
pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (pageBoundaries(internal) == null) return .initInterned("None");
    // What is selected in a shadow tree is a range, whatever its host's place is (Blink's DomSelection::type).
    return .initInterned(if (isCollapsed(boundaries(internal) orelse return .initInterned("None"))) "Caret" else "Range");
}

/// Selection API - direction getter
/// Returns the direction of selection: "none", "forward", or "backward"
pub fn get_direction(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (pageBoundaries(internal) == null) return .initInterned("none");
    // "Directionless" is what a user agent may make of a user's selection, and Crane makes none so: a caret has no direction, however it came
    // to be one, and every range has one, also where a page opened it from a caret (Chrome 160 and Firefox 162; GitHub #1329). What is
    // selected in a shadow tree is a range, as for `type`.
    if (isCollapsed(boundaries(internal) orelse return .initInterned("none"))) return .initInterned("none");
    return .initInterned(if (internal.direction == .backward) "backward" else "forward");
}

// =============================================================================
// Operations
// =============================================================================

/// Selection API - getRangeAt(index)
/// Returns the Range at the specified index.
/// Throws IndexSizeError if index is out of range.
pub fn call_getRangeAt(instance: *runtime.Instance, index: u32) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const ends = pageBoundaries(internal) orelse return noRange(index);
    if (index != 0) return noRange(index);
    // An element that was put before the host does not move a range that stands there, and the host is one place further.
    if (endsWithin(internal) != null and !std.meta.eql(dom.range_boundaries.of(liveRange(internal).?), ends))
        try internal.take(instance, .range, try newRange(instance, ends.start_container, ends.start_offset, ends.end_container, ends.end_offset));
    return liveRange(internal).?;
}

fn noRange(index: u32) error{IndexSizeError} {
    return runtime.exception_text.failWith(error.IndexSizeError, "There is no range {d} in the selection.", .{index});
}

/// Selection API - addRange(range)
/// Adds the specified range to the selection.
/// An existing range is preserved (Chrome/Safari and the Selection spec).
pub fn call_addRange(instance: *runtime.Instance, range: *runtime.Instance) anyerror!void {
    // WebIDL interface conversion, pending shared binding brand checks (CE2-M1).
    if (range.stateAs(interfaces.Range.State) == null) return error.TypeError;
    return addRangeAs(instance, range, .pages);
}

fn addRangeAs(instance: *runtime.Instance, range: *runtime.Instance, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Steps 1-2: require this document and an empty exposed selection.
    // Browser deviation: connected shadow ranges are accepted. Chrome and
    // Firefox pass "adding to selection sets the selection" in tentative/
    // Selection-getComposedRanges-range-update.html; Safari fails (file
    // totals 8/9, 5/9, 2/9 at WPT cc74d2669f). Blink DomSelection::addRange
    // checks OwnerDocument and IsConnected, not the ordinary root:
    // https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/core/editing/dom_selection.cc
    const start = try AbstractRange.get_startContainer(range);
    const end = try AbstractRange.get_endContainer(range);
    if (!isInDocument(internal, start) or !isInDocument(internal, end)) return;
    if (try get_rangeCount(instance) != 0) return;
    // Step 3: associate the supplied object by strong reference, never a copy.
    try put(internal, instance, range, .forward, who);
    focusFollows(range, who);
}

/// Selection API - removeRange(range)
/// Removes the specified range from the selection.
pub fn call_removeRange(instance: *runtime.Instance, range: *runtime.Instance) anyerror!void {
    if (range.stateAs(interfaces.Range.State) == null) return error.TypeError;
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (liveRange(internal) != range) return runtime.exception_text.fail(error.NotFoundError, "This range is not the selection's.");
    try call_removeAllRanges(instance);
}

/// Selection API - removeAllRanges()
/// Removes all ranges from the selection, leaving it empty.
pub fn call_removeAllRanges(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.clear(instance);
}

/// Selection API - empty()
/// Alias for removeAllRanges() (Gecko-compatible)
pub fn call_empty(instance: *runtime.Instance) anyerror!void {
    return call_removeAllRanges(instance);
}

/// Selection API - collapse(node, offset)
/// The selection is a caret at that place afterwards, and without a node
/// there is none.
pub fn call_collapse(instance: *runtime.Instance, node: ?*runtime.Instance, offset: webidl.Opt(u32)) anyerror!void {
    // Steps 1-3: null clears; doctype and length errors precede the document check.
    const target = node orelse return call_removeAllRanges(instance);
    return collapseAs(instance, target, if (offset.was_passed) offset.value else 0, .pages);
}

fn collapseAs(instance: *runtime.Instance, target: *runtime.Instance, off: u32, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    try validateBoundary(target, off);
    // Step 4: the associated document must be a shadow-including ancestor.
    if (!isInDocument(internal, target)) return;
    // Steps 5-7: make and associate a live Range now, before any DOM mutation.
    const range = try newRange(instance, target, off, target, off);
    try put(internal, instance, range, .none, who);
    // Browsers also synchronize editable focus after step 7. The helper
    // follows the canonical position's editable root (row129 Q10/Q20),
    // without changing the exposed Range. Keep this last: a focus listener
    // may replace the selection or navigate.
    @import("html").focus.focusSelectionPosition(target, off);
}

/// Selection API - setPosition(node, offset)
/// Alias for collapse() (WebKit-compatible)
pub fn call_setPosition(instance: *runtime.Instance, node: ?*runtime.Instance, offset: webidl.Opt(u32)) anyerror!void {
    return call_collapse(instance, node, offset);
}

/// Selection API - collapseToStart()
/// Collapses the selection to its start point.
/// Throws InvalidStateError if the selection is empty.
pub fn call_collapseToStart(instance: *runtime.Instance) anyerror!void {
    return collapseToAs(instance, .start, whose(getInternal(instance) orelse return error.InvalidStateError));
}

/// Selection API - collapseToEnd()
/// Collapses the selection to its end point.
/// Throws InvalidStateError if the selection is empty.
pub fn call_collapseToEnd(instance: *runtime.Instance) anyerror!void {
    return collapseToAs(instance, .end, whose(getInternal(instance) orelse return error.InvalidStateError));
}

fn collapseToAs(instance: *runtime.Instance, side: dom.selection.Side, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = boundaries(internal) orelse return error.InvalidStateError;
    const node, const offset = switch (side) {
        .start => .{ b.start_container, b.start_offset },
        .end => .{ b.end_container, b.end_offset },
    };
    // Replace the range, preserving the old Range object and its boundaries.
    try put(internal, instance, try newRange(instance, node, offset, node, offset), .none, who);
}

/// Selection API - extend(node, offset)
/// Moves the focus of the selection to the specified position.
/// The anchor remains unchanged. This changes the selection direction.
pub fn call_extend(instance: *runtime.Instance, node: *runtime.Instance, offset: webidl.Opt(u32)) anyerror!void {
    return extendAs(instance, node, if (offset.was_passed) offset.value else 0, .pages);
}

fn extendAs(instance: *runtime.Instance, node: *runtime.Instance, off: u32, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Steps 1-2: the document check precedes empty-selection and offset errors.
    if (!isInDocument(internal, node)) return;
    const b = boundaries(internal) orelse return error.InvalidStateError;
    try validateBoundary(node, off);
    // Steps 3-7: compare the old anchor with the new focus in their common tree.
    const anchor = if (internal.direction == .backward) b.end_container else b.start_container;
    const anchor_offset = if (internal.direction == .backward) b.end_offset else b.start_offset;
    const same_root = getRoot(anchor) == getRoot(node);
    const backward = same_root and boundary_points.position(DomTree, node, off, anchor, anchor_offset) == .before;
    const range = if (!same_root)
        try newRange(instance, node, off, node, off)
    else if (backward)
        try newRange(instance, node, off, anchor, anchor_offset)
    else
        try newRange(instance, anchor, anchor_offset, node, off);
    // Steps 8-9: replace only after successful validation and construction.
    try put(internal, instance, range, if (backward) .backward else .forward, who);
    focusFollows(range, who);
}

/// Selection API - setBaseAndExtent(anchorNode, anchorOffset, focusNode, focusOffset)
/// Sets the selection to span the specified positions.
pub fn call_setBaseAndExtent(instance: *runtime.Instance, anchorNode: *runtime.Instance, anchorOffset: u32, focusNode: *runtime.Instance, focusOffset: u32) anyerror!void {
    return setEndsAs(instance, anchorNode, anchorOffset, focusNode, focusOffset, .pages);
}

fn setEndsAs(instance: *runtime.Instance, anchorNode: *runtime.Instance, anchorOffset: u32, focusNode: *runtime.Instance, focusOffset: u32, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Steps 1-2: offset validation precedes the associated-document check.
    if (anchorOffset > try nodeLength(anchorNode)) return dom.range_boundaries.noPlace(anchorOffset);
    if (focusOffset > try nodeLength(focusNode)) return dom.range_boundaries.noPlace(focusOffset);
    if (!isInDocument(internal, anchorNode) or !isInDocument(internal, focusNode)) return;
    try validateBoundary(anchorNode, anchorOffset);
    try validateBoundary(focusNode, focusOffset);
    // Steps 3-5: compare boundary points, including ancestor/descendant positions.
    const same_root = getRoot(anchorNode) == getRoot(focusNode);
    const backward = same_root and boundary_points.position(DomTree, focusNode, focusOffset, anchorNode, anchorOffset) == .before;
    // Step 5 tests anchor-before-focus, independently of step 7's direction.
    // Different roots take the else branch; the last Range setter collapses
    // at the anchor. Blink DomSelection::setBaseAndExtent uses this order;
    // Chrome/Firefox pass selection-nested-video.html (WPT 23b0b89b1a).
    const anchor_before_focus = same_root and boundary_points.position(DomTree, anchorNode, anchorOffset, focusNode, focusOffset) == .before;
    const range = if (anchor_before_focus)
        try newRange(instance, anchorNode, anchorOffset, focusNode, focusOffset)
    else
        try newRange(instance, focusNode, focusOffset, anchorNode, anchorOffset);
    // Steps 6-7.
    try put(internal, instance, range, if (backward) .backward else .forward, who);
    focusFollows(range, who);
}

/// Selection API - selectAllChildren(node)
/// Selects all the children of the specified node.
pub fn call_selectAllChildren(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    return selectChildrenAs(instance, node, .pages);
}

fn selectChildrenAs(instance: *runtime.Instance, node: *runtime.Instance, who: Whose) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    // Reject doctypes, then require this document (including its shadow trees).
    // Browser deviation from the cached ordinary-root check: Chrome/Firefox
    // selection-at-nodes-not-part-of-flattened-tree.html 24/24, Safari 13/24
    // at cc74d2669f. Blink DomSelection::selectAllChildren calls setBaseAndExtent.
    if (try interfaces.Node.get_nodeType(node) == interfaces.Node.get_DOCUMENT_TYPE_NODE()) return dom.range_boundaries.doctypeHasNone();
    if (!isInDocument(internal, node)) return;
    // Steps 3-7: child count, including zero for CharacterData, not node length.
    const range = try newRange(instance, node, 0, node, countChildren(node));
    try put(internal, instance, range, .forward, who);
    focusFollows(range, who);
}

/// Selection API - modify(alter, direction, granularity)
/// Modifies the selection by moving it by the specified granularity.
/// This is a complex operation used for keyboard navigation.
///
/// Spec: https://w3c.github.io/selection-api/#dom-selection-modify
///
/// alter: "move" | "extend"
///   - "move": Collapses the selection to the new position
///   - "extend": Extends the selection to the new position
///
/// direction: "forward" | "backward" | "left" | "right"
///   - In LTR text, "forward"/"right" and "backward"/"left" are equivalent
///   - In RTL text, they differ (steps 7 and 8: src/html/caret_sides.zig)
///
/// granularity: "character" | "word" | "sentence" | "line" | "paragraph" |
///              "lineboundary" | "sentenceboundary" | "paragraphboundary" | "documentboundary"
///
/// "character" and "word" move over visible positions (Blink's
/// SelectionModifier, src/html/execcommand/visible_position.zig),
/// "documentboundary" to the first or last of them in the editing host the
/// focus is in, or in the document outside one. "line" and "lineboundary" are
/// the layout's lines (src/html/page_lines.zig, GitHub #1151); with none
/// "lineboundary" is a line's end where no soft wrap can come first (a forced
/// break, a block or host edge), and "line" nothing. The sentence and paragraph
/// granularities, which Firefox does not have, move nothing.
pub fn call_modify(instance: *runtime.Instance, alter: webidl.Opt(runtime.DOMString), direction: webidl.Opt(runtime.DOMString), granularity: webidl.Opt(runtime.DOMString)) anyerror!void {
    // Selection API modify steps 1-3: only ASCII case-insensitive matches
    // are accepted; omitted arguments have no valid keyword default.
    // Blink DomSelection::modify (core/editing/dom_selection.cc) validates
    // these same keywords before consulting layout or moving the selection.
    const alter_slice = if (alter.was_passed) alter.value.asSlice() else "";
    const is_extend = std.ascii.eqlIgnoreCase(alter_slice, "extend");
    if (!is_extend and !std.ascii.eqlIgnoreCase(alter_slice, "move")) return;
    const direction_slice = if (direction.was_passed) direction.value.asSlice() else "";
    const heading = inline for (@typeInfo(dom.selection.Heading).@"enum".field_names) |name| {
        if (std.ascii.eqlIgnoreCase(direction_slice, name)) break @field(dom.selection.Heading, name);
    } else return;
    const granularity_slice = if (granularity.was_passed) granularity.value.asSlice() else "";
    const valid_granularity = for ([_][]const u8{ "character", "word", "sentence", "line", "paragraph", "lineboundary", "sentenceboundary", "paragraphboundary", "documentboundary" }) |keyword| {
        if (std.ascii.eqlIgnoreCase(granularity_slice, keyword)) break true;
    } else false;
    if (!valid_granularity) return;
    return modifyAs(instance, is_extend, heading, granularity_slice, whose(getInternal(instance) orelse return));
}

fn modifyAs(instance: *runtime.Instance, is_extend: bool, heading: dom.selection.Heading, granularity_slice: []const u8, who: Whose) !void {
    // Step 4: an empty selection is unchanged.
    const focus = (endsForEngine(instance) orelse return).focus;
    const focus_node = focus.node;
    const focus_offset = focus.offset;

    const is_character = std.ascii.eqlIgnoreCase(granularity_slice, "character");
    const is_word = std.ascii.eqlIgnoreCase(granularity_slice, "word");
    // "lineboundary" where no renderer is needed: a line that ends at a
    // forced break, a block edge or its host's edge before any soft wrap
    // could (visible_position.zig logicalLineBoundary); elsewhere it stays.
    const is_lineboundary = std.ascii.eqlIgnoreCase(granularity_slice, "lineboundary");
    const is_line = std.ascii.eqlIgnoreCase(granularity_slice, "line");
    // Steps 5-8. ("right" by lines is the next one, whichever way the text runs: Chrome, Safari.)
    var is_forward = heading == .forward or heading == .right;
    var from: @import("html").page_text.Position = .{ .node = focus_node, .offset = focus_offset };
    const side: ?caret_sides.Side = switch (heading) {
        .right => .right,
        .left => .left,
        .forward, .backward => null,
    };
    if (side) |to| {
        if (is_lineboundary or is_character and !is_extend and !isCollapsed(visibleBoundaries(getInternal(instance) orelse return) orelse return)) {
            is_forward = caret_sides.isForwardIn(from, to);
        } else if (is_word) {
            is_forward = caret_sides.isForwardAt(from, to);
        } else if (is_character) switch (caret_sides.step(from, if (caretOf(instance)) |caret| caret.upstream else false, to)) {
            .to => |place| return takeCaretAs(instance, .{ .position = place.position, .upstream = place.upstream }, is_extend, who),
            .along => |along| {
                is_forward = along.is_forward;
                from = along.from;
            },
        };
    }
    if ((is_line or is_lineboundary) and try modifyByLine(instance, is_extend, if (is_line) (if (is_forward) .down else .up) else (if (is_forward) .line_end else .line_start), who)) return;
    const is_documentboundary = std.ascii.eqlIgnoreCase(granularity_slice, "documentboundary");
    if (is_character or is_word or is_lineboundary or is_documentboundary) {
        // Blink's SelectionModifier (selection_modifier.cc) over visible
        // positions, as WebKit's FrameSelection::modify: the caret moves to
        // the next position a caret can be at, not the next DOM offset
        // (src/html/execcommand/visible_position.zig). Null: Blink's modify
        // returns false and the selection stays.
        const vp = @import("html").execcommand.visible_position;
        const internal = getInternal(instance) orelse return;
        var selection: vp.Selection = .{ .focus = .{ .node = from.node, .offset = from.offset } };
        // The Position the previous modify made, while the selection is the
        // one it left.
        if (internal.modify_focus) |kept| {
            const is_there = from.node == focus_node and from.offset == focus_offset;
            if (is_there and std.meta.eql(kept.selection, snapshot(internal))) selection.focus_form = kept.form;
        }
        const bounds = visibleBoundaries(internal) orelse return;
        if (!isCollapsed(bounds)) {
            selection.range = .{
                .start = .{ .node = bounds.start_container, .offset = bounds.start_offset },
                .end = .{ .node = bounds.end_container, .offset = bounds.end_offset },
            };
        }
        const vp_granularity: vp.Granularity = if (is_character) .character else if (is_word) .word else if (is_lineboundary) .lineboundary else .documentboundary;
        const modified = vp.modifyPosition(instance.ctx.allocator, &internal.visible_positions, selection, is_extend, is_forward, vp_granularity) orelse return;
        const target = modified.point;
        if (is_extend) {
            try extendAs(instance, target.node, target.offset, who);
        } else {
            try collapseAs(instance, target.node, target.offset, who);
        }
        internal.modify_focus = .{ .selection = snapshot(internal), .form = modified.form };
        return;
    }
    // "line" with no layout, and "sentence", "sentenceboundary", "paragraph" and
    // "paragraphboundary" (Chrome and Safari have those; Firefox 162 has not):
    // the selection does not move.
}

/// The selection goes to the next line, or to an end of its own, as the page is laid
/// out: from its focus, what is selected too, as in Chrome 160 and Firefox 162 on Linux
/// (wpt-results/lanes/str652/richtext-evidence/arrows4.txt). False: no layout shows a
/// line there.
fn modifyByLine(instance: *runtime.Instance, is_extend: bool, way: page_lines.Way, who: Whose) !bool {
    const from = caretOf(instance) orelse return false;
    try takeCaretAs(instance, page_lines.moved(from, way) orelse return false, is_extend, who);
    return true;
}

/// dom.selection.caretOf: what the last move by lines left with the focus counts while the selection is still
/// the one that it left.
fn caretOf(instance: *runtime.Instance) ?page_lines.Caret {
    const internal = getInternal(instance) orelse return null;
    const focus = (endsForEngine(instance) orelse return null).focus;
    var caret: page_lines.Caret = .{ .position = .{ .node = focus.node, .offset = focus.offset } };
    for ([_]?ModifiedFocus{ internal.modify_focus, internal.modify_start }) |maybe| {
        const kept = maybe orelse continue;
        if (!std.meta.eql(kept.selection, snapshot(internal))) continue;
        caret.upstream = kept.upstream;
        caret.column = kept.column;
        break;
    }
    return caret;
}

/// dom.selection.takeCaret.
fn takeCaret(instance: *runtime.Instance, to: page_lines.Caret, is_extend: bool) anyerror!void {
    return takeCaretAs(instance, to, is_extend, .users);
}

fn takeCaretAs(instance: *runtime.Instance, to: page_lines.Caret, is_extend: bool, who: Whose) !void {
    const internal = getInternal(instance) orelse return;
    const from = caretOf(instance) orelse return;
    internal.modify_start = .{ .selection = snapshot(internal), .upstream = from.upstream, .column = from.column };
    if (is_extend)
        try extendAs(instance, to.position.node, to.position.offset, who)
    else
        try collapseAs(instance, to.position.node, to.position.offset, who);
    internal.modify_focus = .{ .selection = snapshot(internal), .upstream = to.upstream, .column = to.column };
}

/// Result of a position calculation
const PositionResult = struct {
    node: *runtime.Instance,
    offset: u32,
};

/// Count children of a node
fn countChildren(node: *runtime.Instance) u32 {
    var count: u32 = 0;
    var child = firstChild(node);
    while (child != null) {
        count += 1;
        child = nextSibling(child.?);
    }
    return count;
}

/// Selection API - deleteFromDocument()
/// Deletes the content of the selection from the document.
pub fn call_deleteFromDocument(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (visibleBoundaries(internal) == null) return;
    // Delete through the associated live Range; preserve its object identity.
    const before = snapshot(internal);
    defer if (!std.meta.eql(before, snapshot(internal))) {
        scheduleSelectionchange(instance) catch {};
    };
    try Range.call_deleteContents(rangeOfUser(internal).?);
}

/// Selection API - containsNode(node, allowPartialContainment)
/// Returns true if the specified node is part of the selection.
pub fn call_containsNode(instance: *runtime.Instance, node: *runtime.Instance, allowPartialContainment: webidl.Opt(bool)) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = boundaries(internal) orelse return false;
    if (!isInDocument(internal, node) or getRoot(node) != getRoot(b.start_container)) return false;
    // Browser rule: plain DOM containment overcounts nodes absent from the
    // flat tree. Chrome/Firefox pass 24/24 in selection-at-nodes-not-part-of-
    // flattened-tree.html, Safari 13/24 (cc74d2669f). Blink containsNode uses
    // ComputeVisibleSelectionInDomTree after layout; this is its structural
    // exclusion only. Line-box/visible-selection checks require host layout.
    if (!try participatesInFlatTree(internal.allocator, node)) return false;
    const partial = allowPartialContainment.was_passed and allowPartialContainment.value;
    const length = try nodeLength(node);
    return boundary_points.position(DomTree, b.start_container, b.start_offset, node, if (partial) length else 0) != .after and
        boundary_points.position(DomTree, b.end_container, b.end_offset, node, if (partial) 0 else length) != .before;
}

fn participatesInFlatTree(allocator: std.mem.Allocator, node: *runtime.Instance) !bool {
    var current = node;
    while (true) {
        if (dom.shadow_dom_algorithms.assignedSlotOf(current)) |slot| {
            current = slot;
            continue;
        }
        if (current.stateAs(interfaces.ShadowRoot.State) != null) {
            current = interfaces.ShadowRoot.get_host(current) catch return false;
            continue;
        }
        const parent = parentNode(current) orelse return (try interfaces.Node.get_nodeType(current)) == interfaces.Node.get_DOCUMENT_NODE();
        if (dom.shadow_hosts.rootForHost(parent) != null) return false;
        if (parent.stateAs(interfaces.HTMLSlotElement.State) != null) {
            const assigned = try dom.shadow_dom_algorithms.assignedNodes(allocator, parent, false, false);
            defer allocator.free(assigned);
            if (assigned.len != 0) return false;
        }
        current = parent;
    }
}

/// Selection API - getComposedRanges(options)
/// Returns an array of StaticRanges representing the selection,
/// crossing shadow boundaries if shadowRoots are provided.
///
/// Spec: https://w3c.github.io/selection-api/#dom-selection-getcomposedranges
///
/// This method returns the selection's range, potentially adjusted to cross
/// shadow boundaries. If the selection starts or ends inside a shadow tree
/// that is not in the provided shadowRoots array, the range is adjusted to
/// be at the shadow host instead.
///
/// Steps:
/// 1. If this is empty, return an empty array.
/// 2. Get start node/offset and adjust for shadow boundaries
/// 3. Get end node/offset and adjust for shadow boundaries
/// 4. Return array with a single StaticRange
pub fn call_getComposedRanges(instance: *runtime.Instance, options: webidl.Opt(dictionaries.GetComposedRangesOptions)) anyerror!runtime.JSValue {
    const allowed = if (options.was_passed) options.value.shadowRoots else null;
    // WebIDL sequence<ShadowRoot> conversion precedes the method's steps.
    // Local brand checks until the shared binding fix (CE2-M1 point 3).
    if (allowed) |roots| for (roots) |root| {
        if (root.stateAs(interfaces.ShadowRoot.State) == null) return error.TypeError;
    };
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const realm = engine.currentRealm() orelse instance.ctx;
    // Step 1: an empty Selection returns an empty sequence.
    const b = boundaries(internal) orelse return (try engine.createSequenceOfPlatformObjects(realm, &.{})).take();
    // Steps 2-5: rescope each boundary independently through undisclosed roots.
    const start = try adjustForShadowBoundary(b.start_container, b.start_offset, allowed, false);
    const end = try adjustForShadowBoundary(b.end_container, b.end_offset, allowed, true);
    // Step 6: return a new StaticRange in a sequence, using its IDL constructor.
    const range = try interfaces.StaticRange.call_constructor(realm, .{
        .startContainer = start.node,
        .startOffset = start.offset,
        .endContainer = end.node,
        .endOffset = end.offset,
    });
    const generation = runtime.SlabAllocator.generationOf(range);
    errdefer range.releaseIfUnwrapped(generation);
    return (try engine.createSequenceOfPlatformObjects(realm, &.{range})).take();
}

/// Adjust a boundary point for shadow boundaries
/// If the node is in a shadow tree not in the allowed list, move to the host
fn adjustForShadowBoundary(
    node: *runtime.Instance,
    offset: u32,
    allowed_shadow_roots: ?[]const *runtime.Instance,
    is_end: bool,
) !PositionResult {
    var current_node = node;
    var current_offset = offset;

    // Loop while node's root is a shadow root not in allowed list
    while (true) {
        // Get node's root
        const root = getRoot(current_node);

        // Check if root is a shadow root
        if (root.stateAs(interfaces.ShadowRoot.State) == null) {
            // Not a shadow root, we're done
            break;
        }

        // Check if this shadow root is in the allowed list
        if (isShadowRootAllowed(root, allowed_shadow_roots)) {
            break;
        }

        // Get the shadow root's host
        const host = try interfaces.ShadowRoot.get_host(root);

        // Get parent of host
        const parent = (try interfaces.Node.get_parentNode(host)) orelse break;

        // Calculate index of host in parent
        const host_index = getChildIndex(parent, host);

        // Adjust offset based on whether this is start or end
        if (is_end) {
            // For end, offset is index + 1
            current_offset = host_index + 1;
        } else {
            // For start, offset is index
            current_offset = host_index;
        }

        current_node = parent;
    }

    return .{ .node = current_node, .offset = current_offset };
}

/// Get the root node of a node
fn getRoot(node: *runtime.Instance) *runtime.Instance {
    var current = node;
    while (interfaces.Node.get_parentNode(current) catch null) |parent| {
        current = parent;
    }
    return current;
}

/// Check if a shadow root is in the allowed list
fn isShadowRootAllowed(shadow_root: *runtime.Instance, allowed_list: ?[]const *runtime.Instance) bool {
    const list = allowed_list orelse return false;

    // The root may be an ancestor of an explicitly disclosed nested root.
    for (list) |allowed| {
        var current = allowed;
        while (true) {
            if (current == shadow_root) return true;
            if (parentNode(current)) |parent| {
                current = parent;
            } else if (current.stateAs(interfaces.ShadowRoot.State) != null) {
                current = interfaces.ShadowRoot.get_host(current) catch break;
            } else break;
        }
    }
    return false;
}

/// Get the index of a child in its parent
fn getChildIndex(parent: *runtime.Instance, child: *runtime.Instance) u32 {
    var index: u32 = 0;
    var current = firstChild(parent);
    while (current) |c| {
        if (c == child) {
            return index;
        }
        index += 1;
        current = nextSibling(c);
    }
    return index;
}

// =============================================================================
// Helper functions
// =============================================================================

/// Construct and validate both boundaries before publishing a new range.
fn newRange(instance: *runtime.Instance, start: *runtime.Instance, start_offset: u32, end: *runtime.Instance, end_offset: u32) !*runtime.Instance {
    const range = try Range.call_constructor(instance.ctx);
    const generation = runtime.SlabAllocator.generationOf(range);
    errdefer range.releaseIfUnwrapped(generation);
    try Range.call_setStart(range, start, start_offset);
    try Range.call_setEnd(range, end, end_offset);
    return range;
}

fn isInDocument(internal: *const InternalState, node: *runtime.Instance) bool {
    const document = associatedDocument(internal) orelse return false;
    const root = interfaces.Node.call_getRootNode(node, .passed(.{ .composed = true })) catch return false;
    return root == document;
}

/// DOM boundary-point tree adapter; all node reads use the generated interface.
const DomTree = struct {
    pub const Node = *runtime.Instance;
    pub fn parent(node: Node) ?Node {
        return interfaces.Node.get_parentNode(node) catch null;
    }
    pub fn index(node: Node) u32 {
        var result: u32 = 0;
        var sibling = interfaces.Node.get_previousSibling(node) catch null;
        while (sibling) |sibling_node| : (sibling = interfaces.Node.get_previousSibling(sibling_node) catch null) result += 1;
        return result;
    }
};

/// Stringifier - serialize method for toString
/// Spec: https://w3c.github.io/selection-api/#dom-selection-stringifier
///
/// The associated live Range bounds the shared rendered-text collector.
/// Blink DomSelection::toString likewise uses a rendered TextIterator; this
/// leaves Range.toString's raw DOM concatenation unchanged. The binding owns
/// the returned bytes in this Selection's allocator (possibly a different
/// realm from the range's nodes).
pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    const internal = getInternal(instance) orelse return "";
    if (try textControlSelectedText(instance, internal)) |text| return text;
    const b = visibleBoundaries(internal) orelse return "";
    if (b.start_container == b.end_container and b.start_offset == b.end_offset) return "";
    const range = rangeOfUser(internal) orelse return "";
    const common = try Range.get_commonAncestorContainer(range);
    var text = try @import("html").inner_text.getRenderedText(common, b);
    defer text.deinit(common.ctx.allocator);
    if (text.isEmpty()) return "";
    return instance.ctx.allocator.dupe(u8, text.asSlice());
}

/// The stringifier's "If the selection is within a textarea or input
/// element, it must return the selected substring in its value." The
/// selection is within a text control from the focus that took it there
/// (`enterControl`) until a script or the user puts it elsewhere, while the
/// control has the focus: Gecko's getSelection() is then the control's own
/// selection (PresShell::GetLastFocusedFrameSelection), Blink's reads the
/// control's inner editor. "Its value" is the text the control shows,
/// unsanitized (the-input-element/email-set-value.html: all three browsers).
/// Null when it is in none. OWNED by this Selection's allocator.
fn textControlSelectedText(instance: *runtime.Instance, internal: *const InternalState) !?[]const u8 {
    const document = associatedDocument(internal) orelse return null;
    const focused = @import("html").focus.designatedAreaOf(document) orelse return null;
    if (!isIn(internal, focused)) return null;
    const range: [2]u32 = if (dom.form_controls.editorSelection(focused)) |s|
        .{ s.start, s.end }
    else if (isHtmlTextArea(focused))
        .{ try interfaces.HTMLTextAreaElement.get_selectionStart(focused), try interfaces.HTMLTextAreaElement.get_selectionEnd(focused) }
    else
        return null;
    var text = (try dom.form_controls.editorText(focused)) orelse return null;
    defer text.deinit(focused.ctx.allocator);
    const value = text.asSlice();
    const start = infra.wtf8.positionOfCodeUnit(value, range[0]).byte;
    const end = infra.wtf8.positionOfCodeUnit(value, @max(range[0], range[1])).byte;
    return try instance.ctx.allocator.dupe(u8, value[start..end]);
}

fn isHtmlTextArea(element: *runtime.Instance) bool {
    var name = interfaces.Element.get_localName(element) catch return false;
    defer name.deinit(element.ctx.allocator);
    if (!std.mem.eql(u8, name.asSlice(), "textarea")) return false;
    var namespace = (interfaces.Element.get_namespaceURI(element) catch return false) orelse return false;
    defer namespace.deinit(element.ctx.allocator);
    return std.mem.eql(u8, namespace.asSlice(), "http://www.w3.org/1999/xhtml");
}

/// DOM node length through the owning interfaces: CharacterData length (in
/// UTF-16 code units, as Range's), child count otherwise, and zero for
/// attributes and doctypes.
fn nodeLength(node: *runtime.Instance) !u32 {
    return switch (try interfaces.Node.get_nodeType(node)) {
        2, 10 => 0,
        3, 4, 7, 8 => try interfaces.CharacterData.get_length(node),
        else => blk: {
            var length: u32 = 0;
            var child = try interfaces.Node.get_firstChild(node);
            while (child) |current| : (child = try interfaces.Node.get_nextSibling(current)) length += 1;
            break :blk length;
        },
    };
}

/// DOM set-the-start-or-end steps 1-2, in their exception order.
fn validateBoundary(node: *runtime.Instance, offset: u32) !void {
    if (try interfaces.Node.get_nodeType(node) == interfaces.Node.get_DOCUMENT_TYPE_NODE())
        return dom.range_boundaries.doctypeHasNone();
    if (offset > try nodeLength(node)) return dom.range_boundaries.noPlace(offset);
}

fn firstChild(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_firstChild(node) catch null;
}
fn nextSibling(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_nextSibling(node) catch null;
}
fn parentNode(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_parentNode(node) catch null;
}

/// Boundary identity determines whether a programmatic selection changed.
/// Browsers suppress notifications for an equal selection even when its Range
/// object was replaced, a deviation from the spec's blanket "associated
/// with a new range" trigger: Chrome/Firefox/Safari each pass 5/5 in
/// selection/document-selectionchange.html at WPT cc74d2669f (run IDs
/// 6218298311311360, 4877098740350976, 5164107446878208). Blink's
/// core/editing/dom_selection.cc UpdateFrameSelection returns when the
/// selection did not change. https://wpt.fyi/results/selection/document-selectionchange.html
const Snapshot = struct {
    points: ?dom.range_boundaries.Boundaries,
    direction: Direction,
};

/// What the boundary point of a selection's focus does not say of it.
const ModifiedFocus = struct {
    selection: Snapshot,
    form: @import("html").execcommand.visible_position.FocusForm = .point,
    /// After a move by lines: whether it is at the end of a line that wraps there, and the column that the
    /// caret keeps as it goes on (html/page_lines.zig `Caret`).
    upstream: bool = false,
    column: ?@import("platform").Point = null,
};

fn snapshot(internal: *const InternalState) Snapshot {
    return .{ .points = boundaries(internal), .direction = internal.direction };
}

fn scheduleSelectionchange(selection: *runtime.Instance) !void {
    const internal = getInternal(selection) orelse return;
    // What is selected is relevant to the user, and what is no more is not by that (CSS Contain 2 4).
    if (associatedDocument(internal)) |document| {
        @import("html").relevant_contents.heed(document);
        @import("dom").frame_viewers.looksOtherwise(document);
    }
    if (internal.selectionchange_scheduled) return; // Scheduling step 1.
    const document = associatedDocument(internal) orelse return;
    const loop = document.ctx.getOptionalEventLoop() orelse return;
    const task = try internal.allocator.create(SelectionchangeTask);
    task.* = .{
        .allocator = internal.allocator,
        .selection = Link.to(selection),
        .document = Link.to(document),
    };
    task.document_hold.take(document);
    // Step 2, before handoff: a closing queue may synchronously drop/free task.
    internal.selectionchange_scheduled = true;
    // Step 3: user interaction task source. The existing runtime loop is one
    // FIFO and cannot distinguish task sources yet (codex-selection Q5).
    loop.queueTask(.{
        .callback = &SelectionchangeTask.run,
        .context = task,
        .drop = &SelectionchangeTask.drop,
        .document = document,
        .document_generation = task.document.generation,
        .source = .user_interaction,
    });
    // task may already be destroyed; never access it after queueTask.
}

const SelectionchangeTask = struct {
    allocator: std.mem.Allocator,
    selection: Link,
    document: Link,
    document_hold: dom.node_holds.TaskHold = .{},

    fn clearFlag(self: *SelectionchangeTask) void {
        if (self.selection.isLive()) {
            if (getInternal(self.selection.instance)) |internal| internal.selectionchange_scheduled = false;
        }
    }

    fn run(context: ?*anyopaque) void {
        const self: *SelectionchangeTask = @ptrCast(@alignCast(context orelse return));
        defer self.destroy();
        // Firing step 1: clear before dispatch so a listener can queue again.
        self.clearFlag();
        if (!self.document.isLive()) return;
        const document = self.document.instance;
        // Firing step 3: a trusted, non-bubbling, non-cancelable document event.
        const event = interfaces.Event.call_constructor(document.ctx, .initInterned("selectionchange"), .notPassed()) catch return;
        const generation = runtime.SlabAllocator.generationOf(event);
        defer event.releaseIfUnwrapped(generation);
        var event_hold: dom.node_holds.TaskHold = .{};
        event_hold.take(event);
        defer event_hold.release();
        _ = dom.fire_event.dispatchTrusted(document, event) catch {};
    }

    fn drop(context: ?*anyopaque) void {
        const self: *SelectionchangeTask = @ptrCast(@alignCast(context orelse return));
        self.clearFlag();
        self.destroy();
    }

    fn destroy(self: *SelectionchangeTask) void {
        self.document_hold.release();
        self.allocator.destroy(self);
    }
};
