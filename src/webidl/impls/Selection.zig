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

    /// What is selected, where an end of it is in a shadow tree (GitHub #1294, #2106): a live range is of one tree, and holds no more than
    /// one of the two ends then. They are of the one tree that both are in, where the second is empty, or the one of each. `getComposedRanges()`
    /// answers them, they are what is highlighted, and the engine goes by them (`rangeOfUser`; src/dom/selection.zig).
    ends: [2]Marks = .{ .{}, .{} },
    /// The user made it, or the engine for him, and the page is shown the places of the outermost hosts: what a tree holds is its own, and a
    /// closed one keeps it from the page (Blink's DomSelection::ShadowAdjustedNode, WebKit's DOMSelection::shadowAdjustedNode; Firefox names
    /// the nodes). What the page selected itself is where it put it.
    is_users: bool = false,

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
        for (&self.ends) |*marks| {
            for (marks.list.items) |*mark| if (mark.live()) |range| dom.selection.associateRange(range, selection, false);
            marks.list.deinit(self.allocator);
            marks.* = .{};
        }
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
        const points = dom.range_boundaries.of(range) orelse return;
        return self.select(selection, range, null, .of(&points), direction, .pages);
    }

    /// ... and the user's, or the engine's for him: with an end in a shadow tree it is his alone, and the page has the host's place.
    fn setRangeOfUser(self: *InternalState, selection: *runtime.Instance, range: *runtime.Instance, direction: Direction) !void {
        const points = dom.range_boundaries.of(range) orelse return;
        const ends: Places = .of(&points);
        const shown = ends.inDocument();
        if (std.meta.eql(shown, ends)) return self.setRange(selection, range, direction);
        const generation = runtime.SlabAllocator.generationOf(range);
        errdefer range.releaseIfUnwrapped(generation);
        return self.select(selection, try newRange(selection, shown.start.node, shown.start.offset, shown.end.node, shown.end.offset), range, ends, direction, .users);
    }

    /// From `ends.start` to `ends.end`, which are in two trees.
    fn setEnds(self: *InternalState, selection: *runtime.Instance, ends: Places, direction: Direction, who: Whose) !void {
        // ("Set the end" of a range whose start is in another tree sets both: it is collapsed at the later one.)
        const shown = if (who == .users) ends.inDocument() else ends;
        return self.select(selection, try newRange(selection, shown.start.node, shown.start.offset, shown.end.node, shown.end.offset), null, ends, direction, who);
    }

    /// `range` is the page's from now on, and what is selected goes from one of `ends` to the other; `whole`: a range that has both. On an error
    /// the selection has what it had, or `range` alone.
    fn select(self: *InternalState, selection: *runtime.Instance, range: *runtime.Instance, whole: ?*runtime.Instance, ends: Places, direction: Direction, who: Whose) !void {
        const before = snapshot(self);
        try self.take(selection, range);
        defer self.setDirection(selection, direction, before);
        try self.putMarks(selection, whole, ends, who);
    }

    /// The marks of `ends`; none where both are in the document's own tree.
    fn putMarks(self: *InternalState, selection: *runtime.Instance, whole: ?*runtime.Instance, ends: Places, who: Whose) !void {
        // (It may be the one that there is: nothing else keeps that while the marks are made again.)
        var hold: dom.node_holds.TaskHold = .{};
        defer if (whole != null and hold.state == .held) hold.release();
        if (whole) |range| if (self.ends[0].list.getLastOrNull()) |last| if (last.live() == range) hold.take(range);
        self.endMarks(selection);
        self.is_users = who == .users;
        if (!mayBeInShadow(ends.start.node) and !mayBeInShadow(ends.end.node)) return;
        const roots = [2]*runtime.Instance{ getRoot(ends.start.node), getRoot(ends.end.node) };
        if (!isShadowRoot(roots[0]) and !isShadowRoot(roots[1])) return;
        errdefer self.endMarks(selection);
        if (roots[0] == roots[1]) {
            const both = whole orelse try newRange(selection, ends.start.node, ends.start.offset, ends.end.node, ends.end.offset);
            return self.ends[0].put(self.allocator, selection, .start, both, roots[0]);
        }
        for (&self.ends, [2]PositionResult{ ends.start, ends.end }, roots, [2]Marks.Which{ .start, .end }) |*marks, at, root, which|
            try marks.put(self.allocator, selection, which, try newRange(selection, at.node, at.offset, at.node, at.offset), root);
    }

    fn endMarks(self: *InternalState, selection: *runtime.Instance) void {
        self.ends[0].end(selection, .start);
        self.ends[1].end(selection, .end);
    }

    /// ... and take all of it away.
    fn clear(self: *InternalState, selection: *runtime.Instance) void {
        const before = snapshot(self);
        self.end(selection);
        self.endMarks(selection);
        self.setDirection(selection, .none, before);
    }

    fn setDirection(self: *InternalState, selection: *runtime.Instance, direction: Direction, before: Snapshot) void {
        self.direction = direction;
        self.control = null;
        if (!std.meta.eql(before, snapshot(self))) scheduleSelectionchange(selection) catch {};
    }

    /// Keep `range` as the page's. On an error, which is that it could not be kept, the selection has what it had, and a range that script has
    /// not seen, which nothing else keeps, is freed.
    fn take(self: *InternalState, selection: *runtime.Instance, range: *runtime.Instance) !void {
        if (liveRange(self) == range) return;
        const generation = try keep(selection, range, range_slot);
        if (liveRange(self)) |old| dom.selection.associateRange(old, selection, false);
        self.range = range;
        self.range_generation = generation;
        dom.selection.associateRange(range, selection, true);
    }

    /// (One that was freed under the selection is none: its slot may hold another object.)
    fn end(self: *InternalState, selection: *runtime.Instance) void {
        if (self.range == null) return;
        if (liveRange(self)) |old| dom.selection.associateRange(old, selection, false);
        self.range = null;
        self.range_generation = 0;
        engine.forgetTracedChild(selection, range_slot);
    }
};

/// `range` by an edge from `owner` from now on: its generation. On an error one that nobody has seen is freed.
fn keep(owner: *runtime.Instance, range: *runtime.Instance, slot: engine.TracedSlot) !u64 {
    const generation = runtime.SlabAllocator.generationOf(range);
    engine.traceChildChecked(owner, range, slot) catch |err| {
        range.releaseIfUnwrapped(generation);
        return err;
    };
    return generation;
}

/// The two ends of what is selected, the earlier one first (`comesBefore`).
const Places = struct {
    start: PositionResult,
    end: PositionResult,

    fn of(points: *const dom.range_boundaries.Boundaries) Places {
        return .{ .start = .{ .node = points.start_container, .offset = points.start_offset }, .end = .{ .node = points.end_container, .offset = points.end_offset } };
    }

    /// As the page is shown those of its user.
    fn inDocument(self: Places) Places {
        return .{ .start = placeInDocument(self.start.node, self.start.offset), .end = placeInDocument(self.end.node, self.end.offset) };
    }

    fn boundaries(self: Places) dom.range_boundaries.Boundaries {
        return .{ .start_container = self.start.node, .start_offset = self.start.offset, .end_container = self.end.node, .end_offset = self.end.offset };
    }
};

/// Where an end of what is selected is, in shadow trees: live ranges that nobody else has, the last one that end's own.
///
/// The others are where the hosts of the trees around it are, the outermost first, each collapsed in its host before the first child. So the steps
/// that the DOM has for live ranges say where the end is when one of them goes, or anything that it is in: "set its start to (parent, index)"
/// of what went, and what was in there is no more than that place (`Selection.rangeMutated`). So is it in Chrome 160 and
/// Safari 27.3 (WPT selection/shadow-dom/tentative/Selection-getComposedRanges-dom-mutations-removal.html); Firefox 162 loses the end.
/// Each is kept by an edge from the one before it, so that an end that is lifted out of a tree forgets and keeps nothing new.
const Marks = struct {
    list: std.ArrayList(Mark) = .empty,

    const Which = enum { start, end };
    const Mark = struct {
        range: *runtime.Instance,
        generation: u64,
        /// The host that it is in; null for the end's own.
        host: ?*runtime.Instance,

        fn live(self: *const Mark) ?*runtime.Instance {
            return if (runtime.SlabAllocator.generationOf(self.range) == self.generation) self.range else null;
        }
    };

    fn slotOf(comptime which: Which) engine.TracedSlot {
        return if (which == .start) within_slot else end_slot;
    }

    /// `own`, whose tree has the root `root`, and the hosts around that.
    fn put(self: *Marks, allocator: std.mem.Allocator, selection: *runtime.Instance, which: Which, own: *runtime.Instance, root: *runtime.Instance) !void {
        const generation = runtime.SlabAllocator.generationOf(own);
        errdefer own.releaseIfUnwrapped(generation);
        var depth: usize = 0;
        var at = root;
        while (isShadowRoot(at)) : (depth += 1) at = getRoot(try interfaces.ShadowRoot.get_host(at));
        try self.list.ensureTotalCapacity(allocator, depth + 1);
        // (From the outermost in, as each one keeps the next.)
        for (0..depth) |level| {
            at = root;
            for (0..depth - 1 - level) |_| at = getRoot(try interfaces.ShadowRoot.get_host(at));
            const host = try interfaces.ShadowRoot.get_host(at);
            try self.add(selection, which, try newRange(selection, host, 0, host, 0), host);
        }
        try self.add(selection, which, own, null);
    }

    fn add(self: *Marks, selection: *runtime.Instance, which: Which, range: *runtime.Instance, host: ?*runtime.Instance) !void {
        const generation = if (self.list.items.len != 0) try keep(self.list.getLast().range, range, inner_slot) else switch (which) {
            inline else => |one| try keep(selection, range, slotOf(one)),
        };
        self.list.appendAssumeCapacity(.{ .range = range, .generation = generation, .host = host });
        dom.selection.associateRange(range, selection, true);
    }

    fn end(self: *Marks, selection: *runtime.Instance, comptime which: Which) void {
        if (self.list.items.len == 0) return;
        for (self.list.items) |*mark| if (mark.live()) |range| dom.selection.associateRange(range, selection, false);
        @import("dropping").all(&self.list);
        engine.forgetTracedChild(selection, slotOf(which));
    }

    fn place(self: *const Marks) ?dom.range_boundaries.Boundaries {
        const own = self.list.getLastOrNull() orelse return null;
        return dom.range_boundaries.of(own.live() orelse return null);
    }

    /// The host that `range` was in, one of these, has gone with all that is in it, and the end is where `range` is now: the host. Null: it is none of them, or has not.
    fn lifted(self: *Marks, selection: *runtime.Instance, range: *runtime.Instance) ?*runtime.Instance {
        for (self.list.items, 0..) |*mark, i| {
            if (mark.range != range) continue;
            const host = mark.host orelse return null;
            const points = dom.range_boundaries.of(range) orelse return null;
            if (points.start_container == host) return null;
            for (self.list.items[i + 1 ..]) |*inner| if (inner.live()) |one| dom.selection.associateRange(one, selection, false);
            @import("dropping").from(&self.list, i + 1);
            mark.host = null;
            engine.forgetTracedChild(range, inner_slot);
            return host;
        }
        return null;
    }
};

/// The members that a selection keeps its ranges in (engine.traceChildChecked), and a mark the next one inwards (`Marks`).
const range_slot: engine.TracedSlot = .{ .name = "range" };
const within_slot: engine.TracedSlot = .{ .name = "within" };
const end_slot: engine.TracedSlot = .{ .name = "end" };
const inner_slot: engine.TracedSlot = .{ .name = "inner" };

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

/// Where what is selected begins and ends, if that has an end in a shadow tree or is in two trees (`InternalState.ends`), while it is in the document.
fn endsWithin(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    if (internal.ends[0].list.items.len == 0) return null;
    var points = internal.ends[0].place() orelse return null;
    if (isInTwoTrees(internal)) {
        const last = internal.ends[1].place() orelse return null;
        points.end_container = last.end_container;
        points.end_offset = last.end_offset;
    }
    return inDocument(internal, points);
}

/// Its ends are in two trees, or were when they were put there: no range has both.
fn isInTwoTrees(internal: *const InternalState) bool {
    return internal.ends[1].list.items.len != 0;
}

/// What is selected is its user's, in a shadow tree: the page is shown where the hosts are.
fn showsHosts(internal: *const InternalState) bool {
    return internal.is_users and endsWithin(internal) != null;
}

/// The range that the engine goes by, and gives other ends to: what is selected, in a shadow tree too. Null where that is in two trees, which a range is not.
fn rangeOfUser(internal: *const InternalState) ?*runtime.Instance {
    if (endsWithin(internal) == null) return liveRange(internal);
    if (isInTwoTrees(internal)) return null;
    return (if (internal.is_users) null else liveRange(internal)) orelse internal.ends[0].list.getLast().live();
}

/// Whose the next range is that an operation makes of the one there is: the user's stays his.
fn whose(internal: *const InternalState) Whose {
    return if (showsHosts(internal)) .users else .pages;
}

const Whose = enum { pages, users };

/// The point of the document's own tree that stands for (`node`, `offset`): that, or where the outermost host around it is.
fn placeInDocument(node: *runtime.Instance, offset: u32) PositionResult {
    var place: PositionResult = .{ .node = node, .offset = offset };
    if (!mayBeInShadow(node)) return place;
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
        .bounds_of = &boundsForEngine,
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

fn boundsForEngine(selection: *runtime.Instance) ?dom.range_boundaries.Boundaries {
    return visibleBoundaries(getInternal(selection) orelse return null);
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

fn rangeMutated(selection: *runtime.Instance, range: *runtime.Instance, before: *const dom.range_boundaries.Boundaries, by: dom.selection.ChangedBy) void {
    const internal = getInternal(selection) orelse return;
    const b = dom.range_boundaries.of(range) orelse return;
    if (liveRange(internal) != range) return marksMoved(internal, selection, range);
    if (!isInTwoTrees(internal) and std.meta.eql(before.*, b)) return;
    const containers_changed = before.start_container != b.start_container or before.end_container != b.end_container;
    const selected = snapshot(internal);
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
    // The page has given the range that it was shown another end, or both: what is selected goes from there to the other one that it had, in whichever tree that is.
    // (The place was told by then, so a want of memory leaves the range alone as what is selected.)
    if (by != .tree) {
        const were = (if (internal.is_users) null else endsWithin(internal)) orelse before.*;
        var ends: Places = .of(&were);
        const now: Places = .of(&b);
        switch (by) {
            .start => if (comesBefore(ends.end, now.start)) {
                ends = now;
            } else {
                ends.start = now.start;
            },
            .end => if (comesBefore(now.end, ends.start)) {
                ends = now;
            } else {
                ends.end = now.end;
            },
            .range, .contents, .tree => ends = now,
        }
        internal.putMarks(selection, null, ends, .pages) catch {};
        if (std.meta.eql(before.*, b) and std.meta.eql(selected, snapshot(internal))) return;
    }
    scheduleSelectionchange(selection) catch {};
}

/// One of the selection's own ranges has moved (`Marks`).
fn marksMoved(internal: *InternalState, selection: *runtime.Instance, range: *runtime.Instance) void {
    for (&internal.ends) |*marks| for (marks.list.items) |*mark| {
        if (mark.range != range) continue;
        if (mark.host == null) return scheduleSelectionchange(selection) catch {};
        const host = marks.lifted(selection, range) orelse return;
        // "The range should be kept in the shadow because it's referred by JS as a range", and it is the selection's no more (WPT
        // selection/selection-range-in-shadow-after-the-shadow-removed.tentative.html).
        if (!internal.is_users) if (liveRange(internal)) |shown| if (dom.range_boundaries.of(shown)) |points| if (isWithin(points.start_container, host)) internal.end(selection);
        return scheduleSelectionchange(selection) catch {};
    };
}

/// Whether `node` is `host`, or in it or in a shadow tree of it.
fn isWithin(node: *runtime.Instance, host: *runtime.Instance) bool {
    var at = node;
    while (at != host) at = parentNode(at) orelse hostOf(at) orelse return false;
    return true;
}

fn isShadowRoot(node: *runtime.Instance) bool {
    return node.stateAs(interfaces.ShadowRoot.State) != null;
}

fn hostOf(root: *runtime.Instance) ?*runtime.Instance {
    return if (isShadowRoot(root)) interfaces.ShadowRoot.get_host(root) catch null else null;
}

/// Whether `a` comes before `b`, in the order of the document with each shadow tree before the children of its host (WPT
/// selection/shadow-dom/tentative/Selection-getComposedRanges-slot.html: "should follow DOM tree order").
fn comesBefore(a: PositionResult, b: PositionResult) bool {
    // Up from `a`, and in each tree up from `b`, to the tree that both are in, or the hosts around them.
    var one = a;
    var from_host = false;
    while (true) {
        const root = getRoot(one.node);
        var other = b;
        var to_host = false;
        while (true) {
            const other_root = getRoot(other.node);
            if (other_root == root) {
                const position = boundary_points.position(DomTree, one.node, one.offset, other.node, other.offset);
                // (A place that is right where the other's host begins is before all that is in there.)
                return position == .before or (position == .equal and to_host and !from_host);
            }
            other = .{ .node = hostOf(other_root) orelse break, .offset = 0 };
            to_host = true;
        }
        one = .{ .node = hostOf(root) orelse return false, .offset = 0 };
        from_host = true;
    }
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

/// Read the live ranges instead of a second copy of their boundary points. The engine's: what is selected, whatever trees it is in.
fn boundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    return endsWithin(internal) orelse dom.range_boundaries.of(liveRange(internal) orelse return null);
}

/// ... in the document.
fn visibleBoundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    return inDocument(internal, boundaries(internal));
}

/// Those that the page is shown: where the host is now that what the user has is in, and of a range that the page put into a shadow tree
/// itself, there.
fn pageBoundaries(internal: *const InternalState) ?dom.range_boundaries.Boundaries {
    const ends = (if (internal.is_users) endsWithin(internal) else null) orelse return inDocument(internal, dom.range_boundaries.of(liveRange(internal) orelse return null));
    return Places.of(&ends).inDocument().boundaries();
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
    if (showsHosts(internal)) return isCollapsed(pageBoundaries(internal) orelse return true);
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
    if (showsHosts(internal) and !std.meta.eql(if (liveRange(internal)) |range| dom.range_boundaries.of(range) else null, @as(?dom.range_boundaries.Boundaries, ends)))
        try internal.take(instance, try newRange(instance, ends.start_container, ends.start_offset, ends.end_container, ends.end_offset));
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
    // (What a page has selected over two trees is for its own methods the range that it has, which is of one: Chrome 160 and Firefox 162.)
    const b = (if (who == .pages and isInTwoTrees(internal)) pageBoundaries(internal) else boundaries(internal)) orelse return error.InvalidStateError;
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
    const b = (if (who == .pages and isInTwoTrees(internal)) pageBoundaries(internal) else boundaries(internal)) orelse return error.InvalidStateError;
    try validateBoundary(node, off);
    // Steps 3-7: compare the old anchor with the new focus in their common tree.
    const anchor = if (internal.direction == .backward) b.end_container else b.start_container;
    const anchor_offset = if (internal.direction == .backward) b.end_offset else b.start_offset;
    const same_root = getRoot(anchor) == getRoot(node);
    // (Step 5 is for a page: what its user extends is selected from where he began.)
    if (!same_root and who == .users) return setEndsAs(instance, anchor, anchor_offset, node, off, who);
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
    // Steps 3-5 and 7: compare boundary points, including ancestor/descendant positions; of two trees too (`comesBefore`).
    const anchor: PositionResult = .{ .node = anchorNode, .offset = anchorOffset };
    const focus: PositionResult = .{ .node = focusNode, .offset = focusOffset };
    const backward = comesBefore(focus, anchor);
    const ends: Places = if (backward) .{ .start = focus, .end = anchor } else .{ .start = anchor, .end = focus };
    const direction: Direction = if (backward) .backward else .forward;
    // Step 6.
    if (getRoot(anchorNode) == getRoot(focusNode))
        try put(internal, instance, try newRange(instance, ends.start.node, ends.start.offset, ends.end.node, ends.end.offset), direction, who)
    else
        try internal.setEnds(instance, ends, direction, who);
    if (who == .pages) if (liveRange(internal)) |range| focusFollows(range, who);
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
        if (isInTwoTrees(internal)) {
            // (To the end of it that is on that side.)
            if (!is_extend and is_character and !isCollapsed(bounds)) return if (is_forward) collapseAs(instance, bounds.end_container, bounds.end_offset, who) else collapseAs(instance, bounds.start_container, bounds.start_offset, who);
        } else if (!isCollapsed(bounds)) {
            selection.range = .{
                .start = .{ .node = bounds.start_container, .offset = bounds.start_offset },
                .end = .{ .node = bounds.end_container, .offset = bounds.end_offset },
            };
        }
        const vp_granularity: vp.Granularity = if (is_character) .character else if (is_word) .word else if (is_lineboundary) .lineboundary else .documentboundary;
        const modified = vp.modifyPosition(instance.ctx.allocator, &internal.visible_positions, selection, is_extend, is_forward, vp_granularity) orelse return;
        const target = modified.point;
        if (is_extend) {
            try extendFrom(internal, instance, target.node, target.offset, who);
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
        try extendFrom(internal, instance, to.position.node, to.position.offset, who)
    else
        try collapseAs(instance, to.position.node, to.position.offset, who);
    internal.modify_focus = .{ .selection = snapshot(internal), .upstream = to.upstream, .column = to.column };
}

/// The focus goes to (`node`, `offset`) from where it was: what is selected over two trees keeps its anchor.
fn extendFrom(internal: *InternalState, instance: *runtime.Instance, node: *runtime.Instance, offset: u32, who: Whose) !void {
    const anchor = (endsForEngine(instance) orelse return).anchor;
    if (!isInTwoTrees(internal) and getRoot(anchor.node) == getRoot(node)) return extendAs(instance, node, offset, who);
    return setEndsAs(instance, anchor.node, anchor.offset, node, offset, who);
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
    // (Of what a user has over two trees nothing goes: the page's range has the hosts in it.)
    try Range.call_deleteContents((if (isInTwoTrees(internal) and !internal.is_users) liveRange(internal) else rangeOfUser(internal)) orelse return);
}

/// Selection API - containsNode(node, allowPartialContainment)
/// Returns true if the specified node is part of the selection.
pub fn call_containsNode(instance: *runtime.Instance, node: *runtime.Instance, allowPartialContainment: webidl.Opt(bool)) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const b = boundaries(internal) orelse return false;
    const in_two = isInTwoTrees(internal);
    if (!isInDocument(internal, node) or (!in_two and getRoot(node) != getRoot(b.start_container))) return false;
    // Browser rule: plain DOM containment overcounts nodes absent from the
    // flat tree. Chrome/Firefox pass 24/24 in selection-at-nodes-not-part-of-
    // flattened-tree.html, Safari 13/24 (cc74d2669f). Blink containsNode uses
    // ComputeVisibleSelectionInDomTree after layout; this is its structural
    // exclusion only. Line-box/visible-selection checks require host layout.
    if (!try participatesInFlatTree(internal.allocator, node)) return false;
    const partial = allowPartialContainment.was_passed and allowPartialContainment.value;
    const length = try nodeLength(node);
    if (in_two) {
        const ends: Places = .of(&b);
        return !comesBefore(.{ .node = node, .offset = if (partial) length else 0 }, ends.start) and !comesBefore(ends.end, .{ .node = node, .offset = if (partial) 0 else length });
    }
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

/// Whether `node` may be in a shadow tree: its document has one, or had one. (Who asks after its root in every other goes up the tree for nothing,
/// twice at each `focus()` of a field.)
fn mayBeInShadow(node: *runtime.Instance) bool {
    const document = (dom.instance_bridge.getNodeBase(node) orelse return true).getNodeDocument() orelse return true;
    return document.documentBits().shadow_trees_seen;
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
    if (isInTwoTrees(internal)) return textOfTrees(instance, .of(&b));
    const range = rangeOfUser(internal) orelse return "";
    const common = try Range.get_commonAncestorContainer(range);
    var text = try @import("html").inner_text.getRenderedText(common, b);
    defer text.deinit(common.ctx.allocator);
    if (text.isEmpty()) return "";
    return instance.ctx.allocator.dupe(u8, text.asSlice());
}

/// The text between `ends`, which are in two trees: what is behind the first one in each tree around it, then what is between the two in the tree
/// that both are in, and what is before the last one in each tree around that. Each tree is on lines of its own. (Safari 27.3 has the text
/// of the trees on the way too; Chrome 160 stops at the end of the first tree, and Firefox 162 says nothing.)
fn textOfTrees(instance: *runtime.Instance, ends: Places) !runtime.USVString {
    const allocator = instance.ctx.allocator;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var from = ends.start;
    while (true) {
        const root = getRoot(from.node);
        // (Up from the last one to this tree, if it is around that.)
        var to: ?PositionResult = ends.end;
        while (to) |at| {
            const its = getRoot(at.node);
            if (its == root) break;
            to = if (hostOf(its)) |host| .{ .node = host, .offset = 0 } else null;
        }
        const last: PositionResult = to orelse .{ .node = root, .offset = countChildren(root) };
        try appendText(allocator, &out, instance, from, last);
        if (to != null) break;
        from = behindHost(hostOf(root) orelse break) orelse break;
    }
    // Down again, from the tree that both are in.
    const common = getRoot(from.node);
    var depth: usize = 0;
    var root = getRoot(ends.end.node);
    while (root != common) : (depth += 1) root = getRoot(hostOf(root) orelse break);
    while (depth != 0) {
        depth -= 1;
        var at = ends.end;
        for (0..depth) |_| at = .{ .node = hostOf(getRoot(at.node)).?, .offset = 0 };
        try appendText(allocator, &out, instance, .{ .node = getRoot(at.node), .offset = 0 }, at);
    }
    if (out.items.len == 0) {
        out.deinit(allocator);
        return "";
    }
    return out.toOwnedSlice(allocator);
}

/// Before the children of `host`, which come behind its shadow tree where that shows them, and else behind the host.
fn behindHost(host: *runtime.Instance) ?PositionResult {
    const parent = parentNode(host) orelse return null;
    return .{ .node = parent, .offset = getChildIndex(parent, host) + 1 };
}

fn appendText(allocator: std.mem.Allocator, out: *std.ArrayList(u8), instance: *runtime.Instance, from: PositionResult, to: PositionResult) !void {
    if (!comesBefore(from, to)) return;
    const range = try newRange(instance, from.node, from.offset, to.node, to.offset);
    const generation = runtime.SlabAllocator.generationOf(range);
    defer range.releaseIfUnwrapped(generation);
    const common = try Range.get_commonAncestorContainer(range);
    var text = try @import("html").inner_text.getRenderedText(common, dom.range_boundaries.of(range) orelse return);
    defer text.deinit(common.ctx.allocator);
    const own = std.mem.trim(u8, text.asSlice(), "\n");
    if (own.len == 0) return;
    if (out.items.len != 0) try out.append(allocator, '\n');
    try out.appendSlice(allocator, own);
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
