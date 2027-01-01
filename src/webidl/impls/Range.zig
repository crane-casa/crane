//! Implementation for Range interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-range
//! WHATWG DOM Standard §5
//!
//! A Range object represents a sequence of content within the node tree.
//! Each range has a start and an end which are boundary points.
//! A boundary point is a tuple consisting of a node and an offset.
//!
//! Unlike StaticRange, Range objects are "live" - they update when the DOM mutates.
//!
//! Migrated from: webidl/src/dom/Range.zig

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const Range = interfaces.Range;
const range_boundaries = @import("dom").range_boundaries;
const boundary_points = @import("dom").boundary_points;
const dom = @import("dom");
const NodeBase = dom.NodeBase;
const OwnFragment = dom.mutation.OwnFragment;
const NodeMemberHold = dom.node_holds.NodeMemberHold;
const Link = @import("dom").same_object.Link;
const document_internals = @import("dom").document_internals;
const invariant = @import("invariant");
const debug_checks = @import("builtin").mode == .debug;

pub const State = Range.State;
const Own = runtime.OwnState(State, InternalState);

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    InvalidNodeTypeError,
    IndexSizeError,
    WrongDocumentError,
    NotSupportedError,
    HierarchyRequestError,
    NotFoundError,
    OutOfMemory,
};

/// Range comparison constants
pub const START_TO_START: u16 = 0;
pub const START_TO_END: u16 = 1;
pub const END_TO_END: u16 = 2;
pub const END_TO_START: u16 = 3;

/// Internal state for Range implementation
/// Stores boundary points that update when the tree mutates
pub const InternalState = struct {
    /// In the range's own State (runtime.OwnState): a range is made and freed often, a page that measures or highlights text makes one for
    /// each piece of it, and a block of its own for this was 390 instructions of each.
    pub const embedded_in_state = true;

    /// The offsets of the two boundary points. Their nodes are the ones that the two holds below hold (`startNode`, `endNode`).
    start_offset: u32 = 0,
    end_offset: u32 = 0,
    /// The node that selectNode() was given, while nobody has asked for the two offsets since: the start is right before it, the end right
    /// behind it, and `counted` finds its place among its siblings. A page that goes along a list selects each item, and reads the offsets
    /// of few. Whatever changes the siblings reads each range's points first (dom.mutation's live-range steps), so its place is still the
    /// one it had; a Debug build counts at once too, and compares. Blink's RangeBoundaryPoint keeps the child before the boundary and
    /// counts when it is asked (core/dom/range_boundary_point.h), and so does WebKit's (dom/RangeBoundaryPoint.h).
    around: ?*NodeBase = null,

    /// Owner document - needed for per-document range tracking
    owner_document: ?*runtime.Instance = null,
    /// The owner document's slab generation when this range registered with
    /// it. The document lists its live ranges, by `link`, and walks them on
    /// every mutation, so a range must leave the list when it is freed - but
    /// only if the document it joined is still the object at that address.
    owner_generation: u64 = 0,
    link: document_internals.LiveObjects.Link = .{},

    /// What keeps the two boundary points' containers, for the range and for
    /// script (GitHub #785): one counted reference on each, named to the
    /// collector (`traceHeldNodes`), so a range script holds keeps its start
    /// and end nodes, and through them their trees and their document. A
    /// boundary that moves is two counts, whether the range's own methods or
    /// the live-range steps of the mutation algorithms move it; nothing is
    /// written on the range's wrapper, and no wrapper is made for a node.
    /// WebKit: RangeBoundaryPoint's `Ref<Node> m_container` (Source/WebCore/
    /// dom/RangeBoundaryPoint.h), so a collapsed range holds its node twice,
    /// and JSRange::visitAdditionalChildrenInGCThread; Blink: Range::Trace
    /// visits start_ and end_ (core/dom/range.cc). They were bare pointers
    /// once, and a range whose nodes' tree was collected answered from freed
    /// nodes, or crashed (lane ownerdoc, crane/od-range-keeps-its-
    /// containers.html), then an edge from the range's wrapper each.
    ///
    /// A range native code makes for itself - Selection's - has a wrapper as
    /// soon as something script can reach keeps it, which is before script
    /// can ask for its nodes: only then can the page tell one wrapper of a
    /// node from another.
    start_hold: NodeMemberHold = .{},
    end_hold: NodeMemberHold = .{},

    /// Deliberately weak: Selection already traces this Range, and an otherwise
    /// unreferenced Selection must not be rooted by a script-held Range. The
    /// generation check is the weak-link behavior, not a substitute for a hold.
    /// (Two words of its own: as an optional Link they were three, in every range, and few are a Selection's.)
    selection: ?*runtime.Instance = null,
    selection_generation: u64 = 0,

    /// The nodes of the two boundary points; null only before the range has any.
    pub inline fn startNode(self: *const InternalState) ?*runtime.Instance {
        return self.start_hold.hold.node;
    }

    pub inline fn endNode(self: *const InternalState) ?*runtime.Instance {
        return self.end_hold.hold.node;
    }

    /// runtime.VTable.ends_plainly: `deinit` would find its two holds and its place in its document's list and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "start_offset", "end_offset", "around", "owner_document", "owner_generation", "link", "start_hold", "end_hold", "selection", "selection_generation" });
        }
        return NodeMemberHold.may_end_plainly;
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void {
        const self: *InternalState = &state._embedded;
        self.leaveDocument();
        self.start_hold.letBothGo(&self.end_hold, queue);
    }

    /// Leave the document's live-range list, which mutation.zig walks on
    /// every insert and remove. Blink holds that list weakly
    /// (HeapHashSet<WeakMember<Range>>); here the range removes itself.
    /// Teardown can free the document first, and the slab reissues its
    /// address, so check it is still the document the range joined.
    fn leaveDocument(self: *InternalState) void {
        const document = self.owner_document orelse return;
        self.owner_document = null;
        if (self.owner_generation != 0 and runtime.SlabAllocator.generationOf(document) == self.owner_generation) document_internals.LiveObjects.leave(&self.link);
    }

    /// VTable.trace_held_nodes: what the range's wrapper keeps, its two
    /// boundary points' containers.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = Own.get(instance) orelse return;
        internal.start_hold.trace(tracer);
        internal.end_hold.trace(tracer);
    }
};

/// The edges an engine that traces no held node keeps in the holds' place
/// (`NodeMemberHold`).
const start_slot: engine.TracedSlot = .{ .name = "startContainer" };
const end_slot: engine.TracedSlot = .{ .name = "endContainer" };

/// `range` starts at (node, offset) from here on: it holds the node, which says from now on that a range was there.
fn startAt(range: *runtime.Instance, internal: *InternalState, node: *runtime.Instance, offset: u32) void {
    internal.start_hold.set(range, node, start_slot);
    internal.start_offset = offset;
    range_boundaries.noteContainer(node);
}

/// ... and ends there.
fn endAt(range: *runtime.Instance, internal: *InternalState, node: *runtime.Instance, offset: u32) void {
    internal.end_hold.set(range, node, end_slot);
    internal.end_offset = offset;
    range_boundaries.noteContainer(node);
}

/// This Range's state, or null when `instance` is not a Range: the brand check,
/// as ProcessingInstruction's and HTMLLinkElement's (lane crash1 b2, the SAFETY
/// item of perf3 D1). dom.range_boundaries promises null "for an object with no
/// Range state" (`points`): a document's live-range walks (dom.mutation,
/// execCommand) hand it each listed entry, and boundariesOf answers for every
/// AbstractRange. Its offsets are counted.
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return counted(Own.get(instance) orelse return null);
}

/// `internal` with its two offsets, which selectNode() leaves for who asks (`InternalState.around`).
inline fn counted(internal: *InternalState) *InternalState {
    if (internal.around != null) countAround(internal);
    return internal;
}

noinline fn countAround(internal: *InternalState) void {
    const node = internal.around.?;
    internal.around = null;
    const parent = node.parent_node orelse invariant.fail(@src(), "the node that a range is around left its parent, and the range was not asked for its points before");
    const index = dom.child_index.indexOf(parent, node);
    if (debug_checks) invariant.assert(index == internal.start_offset and index + 1 == internal.end_offset, @src());
    internal.start_offset = index;
    internal.end_offset = index + 1;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    range_boundaries.install(&boundariesOf);
    range_boundaries.installLiveRange(.{
        .start = &startLive,
        .update_owner_document = &updateOwnerDocument,
        .points = &livePoints,
        .next_in = &nextIn,
        .set_start = &setStartBoundary,
        .set_end = &setEndBoundary,
        .set_start_offset = &setStartOffset,
        .set_end_offset = &setEndOffset,
    });
    dom.selection.install(.{ .associate_range = &associateSelection });
}

fn associateSelection(range: *runtime.Instance, selection: *runtime.Instance, associated: bool) void {
    const internal = getInternal(range) orelse return;
    if (associated) {
        internal.selection = selection;
        internal.selection_generation = runtime.SlabAllocator.generationOf(selection);
    } else if (internal.selection == selection) {
        internal.selection = null;
    }
}

/// No boundary reads on unselected ranges. A selected range's pre/post points
/// suppress setter no-ops; DOM mutation setters take the same path.
fn selectedBoundaries(internal: *const InternalState) ?range_boundaries.Boundaries {
    if (internal.selection == null) return null;
    return .{
        .start_container = internal.startNode() orelse return null,
        .start_offset = internal.start_offset,
        .end_container = internal.endNode() orelse return null,
        .end_offset = internal.end_offset,
    };
}

fn notifySelection(range: *runtime.Instance, internal: *InternalState, before: ?range_boundaries.Boundaries, by: dom.selection.ChangedBy) void {
    const old = before orelse return;
    const link: Link = .{ .instance = internal.selection orelse return, .generation = internal.selection_generation };
    if (!link.isLive()) {
        internal.selection = null;
        return;
    }
    const after = selectedBoundaries(internal);
    // (An operation that leaves the range as it was may be told too: what is selected may have been more than that, `Selection.rangeMutated`.)
    if ((by != .tree and by != .contents) or !std.meta.eql(before, after)) {
        // Selection API selectionchange: a selected Range boundary changed.
        // Blink RangeUpdateScope updates the associated selection on exit;
        // our hook checks the association and queues without dispatching
        // inside a mutation. This notifier reads no Range state after handoff.
        dom.selection.rangeMutated(link.instance, range, &old, by);
    }
}

/// What a range may be given at construction (`initWith`): the node that it starts and ends in, before the first child, as a live range:
/// createRange()'s document.
pub const construction_args = .{"within"};

/// The range's own construction steps, and with `within` the ones of `startLive` in the same writes, as a tree walker's.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = Own.createFor(StateType, instance);
    internal.* = .{};
    if (comptime !@hasField(@TypeOf(args), "within")) return;
    errdefer Own.remove(instance);
    try startIn(internal, instance, args.within, 0);
}

/// This kind of range's answer to AbstractRange's boundary-point getters.
fn boundariesOf(range: *runtime.Instance) ?range_boundaries.Boundaries {
    if (range.stateAs(State) == null) return null;
    const internal = getInternal(range) orelse return null;
    return .{
        .start_container = internal.startNode() orelse return null,
        .start_offset = internal.start_offset,
        .end_container = internal.endNode() orelse return null,
        .end_offset = internal.end_offset,
    };
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.start_hold.release(instance, start_slot);
    internal.end_hold.release(instance, end_slot);
    internal.leaveDocument();
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// DOM §5 - Range constructor
/// The new Range() constructor steps are to set this's start and end to
/// (current global object's associated Document, 0).
pub fn call_constructor(instance: *runtime.Instance) !void {
    // The generated constructor made `instance` (WebIDL 3.7.1 step 1.8) and
    // frees it whole when a step fails (lane ctor1).
    // "the current global object's associated Document"
    const document = currentDocument(instance.ctx) orelse return error.InvalidStateError;

    // Set this's start and end to (document, 0), and make it live.
    try startLive(instance, baseOf(document), 0);
}

/// Set the start and end of `range`, which has just been made and has no boundary point, no document and no selection, to
/// (node, offset), and make it a live range of node's node document: that lists it, so that mutations move it.
/// `dom.range_boundaries.startLive` is how Document's createRange() reaches this; the constructor uses it directly.
fn startLive(range: *runtime.Instance, node: *NodeBase, offset: u32) anyerror!void {
    const internal = Own.get(range) orelse return error.InvalidStateError;
    return startIn(internal, range, node, offset);
}

inline fn startIn(internal: *InternalState, range: *runtime.Instance, node: *NodeBase, offset: u32) !void {
    invariant.assert(internal.owner_document == null and internal.startNode() == null, @src());
    const container = node.registeredInstance() orelse return error.InvalidStateError;
    if (node.getNodeDocument()) |document| if (document.registeredInstance()) |listed_by| try joinDocument(internal, range, listed_by);
    internal.start_offset = offset;
    internal.end_offset = offset;
    internal.start_hold.takeBoth(&internal.end_hold, range, node, start_slot, end_slot);
    range_boundaries.noteContainer(container);
}

/// Blink's Range::UpdateOwnerDocumentIfNeeded. A live range is kept in the
/// live-range list of its start node's node document, and a mutation walks
/// only the list of the document it happens in. When adoption moves the
/// range's boundary nodes to another document, the range moves lists with
/// them - or removing a node there would pass it by and leave it pointing at
/// a child that is gone.
fn updateOwnerDocument(range: *runtime.Instance) anyerror!void {
    const internal = getInternal(range) orelse return;
    const start = internal.startNode() orelse return;
    const document = documentOf(start) orelse return;

    const joined_live = if (internal.owner_document) |old|
        internal.owner_generation != 0 and runtime.SlabAllocator.generationOf(old) == internal.owner_generation
    else
        false;
    if (joined_live and internal.owner_document.? == document) return;
    if (joined_live) document_internals.unregisterRange(internal.owner_document.?, &internal.link);
    try joinDocument(internal, range, document);
}

/// `node`'s node document (DOM 4.4); a document is its own.
fn documentOf(node: *runtime.Instance) ?*runtime.Instance {
    return (baseOf(node).getNodeDocument() orelse return null).registeredInstance();
}

/// Register `range` as one of `document`'s live ranges, remembering which
/// document it joined so `deinit` can leave again.
fn joinDocument(internal: *InternalState, range: *runtime.Instance, document: *runtime.Instance) !void {
    try document_internals.registerRange(document, range, &internal.link);
    internal.owner_document = document;
    internal.owner_generation = runtime.SlabAllocator.generationOf(document);
}

/// The current global object's associated Document: the realm's Window's
/// document.
fn currentDocument(ctx: runtime.Context) ?*runtime.Instance {
    const realm = ctx.realm orelse return null;
    const window_ptr = realm.global_object orelse return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(window_ptr));
    return interfaces.Window.get_document(window) catch null;
}

// =============================================================================
// Range Attributes
// =============================================================================

/// `commonAncestorContainer`, a direct member (codegen direct_members.zig), DOM 5.5: "Let container be start node. While container is not an
/// inclusive ancestor of end node, let container be container's parent. Return container." The same node in one climb from each of the
/// two (dom.range_contents).
pub fn direct_commonAncestorContainer(state: *const State) error{AskGeneric}!?*const NodeBase {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    const start = internal.start_hold.treeNode() orelse return error.AskGeneric;
    const end = internal.end_hold.treeNode() orelse return error.AskGeneric;
    return dom.range_contents.commonAncestor(start, end) orelse error.AskGeneric;
}

pub fn get_commonAncestorContainer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const container = direct_commonAncestorContainer(instance.getState(State)) catch return error.InvalidStateError;
    return container.?.registeredInstance() orelse error.InvalidStateError;
}

// =============================================================================
// Range Mutation Methods
// =============================================================================

/// The tree node of a boundary point's node, which the range holds, of an argument, or of a node of their trees.
inline fn baseOf(node: *runtime.Instance) *NodeBase {
    return dom.node_base.ofLiveNode(node) orelse invariant.fail(@src(), "a boundary point's node is a live node");
}

/// A node's length (DOM 4.2): 0 for a DocumentType or Attr node, the number
/// of code units of a CharacterData node's data, and otherwise the number of
/// its children.
fn getNodeLength(node: *runtime.Instance) u32 {
    return lengthOf(baseOf(node));
}

fn lengthOf(node: *const NodeBase) u32 {
    return switch (node.node_type) {
        NodeBase.DOCUMENT_TYPE_NODE, NodeBase.ATTRIBUTE_NODE => 0,
        NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE, NodeBase.PROCESSING_INSTRUCTION_NODE, NodeBase.COMMENT_NODE => dom.character_data.Data.ofLeaf(node).getLength(),
        else => @intCast(node.childCount()),
    };
}

/// Whether `offset` is no greater than `node`'s length: its children are counted no further.
fn reaches(node: *const NodeBase, offset: u32) bool {
    if (offset == 0) return true;
    if (node.firstChild() == null) return offset <= lengthOf(node);
    var at = node.firstChild();
    for (1..offset) |_| at = (at orelse return false).next_sibling;
    return at != null;
}

/// Is `node` a CharacterData node: Text, CDATASection, ProcessingInstruction
/// or Comment?
fn isCharacterData(node: *runtime.Instance) bool {
    return switch (baseOf(node).node_type) {
        NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE, NodeBase.PROCESSING_INSTRUCTION_NODE, NodeBase.COMMENT_NODE => true,
        else => false,
    };
}

/// The tree that the contents algorithms walk, by its own links: a range in a page of many levels asks for a parent at each of them,
/// for each level.
const DomTree = struct {
    pub const Node = *runtime.Instance;
    pub inline fn parent(node: Node) ?Node {
        return instanceOf(baseOf(node).parent_node);
    }
    pub inline fn firstChild(node: Node) ?Node {
        return instanceOf(baseOf(node).firstChild());
    }
    pub inline fn nextSibling(node: Node) ?Node {
        return instanceOf(baseOf(node).next_sibling);
    }
    /// "The index of an object is its number of preceding siblings."
    pub fn index(node: Node) u32 {
        const child = baseOf(node);
        return dom.child_index.indexOf(child.parent_node orelse return 0, child);
    }
};

inline fn instanceOf(node: ?*NodeBase) ?*runtime.Instance {
    return (node orelse return null).registeredInstance();
}

/// Helper: Get the index of a child node within its parent
fn getChildIndex(parent: *runtime.Instance, child: *runtime.Instance) ?u32 {
    const node = baseOf(child);
    return if (node.parent_node == baseOf(parent)) dom.child_index.indexOf(baseOf(parent), node) else null;
}

/// A node's root: "the object's parent's root if it has a parent, and the
/// object itself otherwise."
fn getRoot(node: *runtime.Instance) *runtime.Instance {
    var at = baseOf(node);
    while (at.parent_node) |parent| at = parent;
    return at.instance();
}

/// DOM 5.2: the position of the boundary point (node, offset) relative to
/// (other, other_offset); null when the nodes have different roots.
fn positionOf(node: *runtime.Instance, offset: u32, other: *runtime.Instance, other_offset: u32) ?boundary_points.Position {
    return boundary_points.positionInTree(boundary_points.Links, baseOf(node), offset, baseOf(other), other_offset);
}

/// DOM §5.3 - Range.setStart(node, offset)
/// Sets the start of the range to the given boundary point
pub fn call_setStart(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!void {
    return setBoundary(.start, instance, node, offset);
}

/// DOM §5.3 - Range.setEnd(node, offset)
/// Sets the end of the range to the given boundary point
pub fn call_setEnd(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!void {
    return setBoundary(.end, instance, node, offset);
}

const Boundary = enum { start, end };

/// DOM 5.5 "To set the start or end of a range to a boundary point (node, offset)".
fn setBoundary(comptime which: Boundary, range: *runtime.Instance, container: *runtime.Instance, offset: u32) anyerror!void {
    const internal = getInternal(range) orelse return error.InvalidStateError;
    const node = dom.instance_bridge.getNodeBase(container) orelse return error.InvalidStateError;
    // Step 1: "If node is a doctype, then throw an "InvalidNodeTypeError" DOMException."
    if (node.node_type == NodeBase.DOCUMENT_TYPE_NODE) return range_boundaries.doctypeHasNone();
    // Step 2: "If offset is greater than node's length, then throw an "IndexSizeError" DOMException."
    if (!reaches(node, offset)) return range_boundaries.noPlace(offset);
    const before = selectedBoundaries(internal);
    const previous_start = internal.startNode();
    // Steps 3 and 4, for the start: "If range's root is not node's root or boundaryPoint is after range's end, then set range's end to
    // boundaryPoint. Set range's start to boundaryPoint." For the end the same, where it is before the range's start.
    const other = if (which == .start) internal.endNode() else internal.startNode();
    const other_offset = if (which == .start) internal.end_offset else internal.start_offset;
    const both = if (other) |there| both: {
        const position = positionOf(container, offset, there, other_offset) orelse break :both true;
        break :both position == (if (which == .start) .after else .before);
    } else false;
    if (which == .start or both) startAt(range, internal, container, offset);
    if (which == .end or both) endAt(range, internal, container, offset);
    defer notifySelection(range, internal, before, if (which == .start) .start else .end);
    // Only a changed container can change the node document during this
    // synchronous setter. Adoption already calls updateOwnerDocument through
    // range_boundaries. Avoid its lookup on offset-only changes (Q19).
    // A moved boundary must join the new live-range list so removals find it.
    // Blink Range::setStart/SetDocument:
    // https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/core/dom/range.cc
    if (internal.startNode() != previous_start) try updateOwnerDocument(range);
}

// The boundaries, as direct members (codegen direct_members.zig), GitHub #785.

const Point = struct { node: *NodeBase, offset: u32 };

fn movable(state: *State) error{AskGeneric}!*InternalState {
    return counted(@constCast(Own.ofState(state) orelse return error.AskGeneric));
}

/// `range`'s start and end are these from now on: where nothing ends with it, nobody is told of it, and the range stays on the list
/// of the document it is on. Everything that can say no is asked before the first write.
fn place(internal: *InternalState, start: Point, end: Point) error{AskGeneric}!void {
    // A selected range tells its Selection.
    if (internal.selection != null) return error.AskGeneric;
    const from = internal.start_hold.treeNode() orelse return error.AskGeneric;
    const to = internal.end_hold.treeNode() orelse return error.AskGeneric;
    if (from != start.node or to != end.node) {
        if (from != start.node and !staysListed(internal, from, start.node)) return error.AskGeneric;
        if (start.node == end.node and from == to) {
            // One node before and after: what selects a node, or all that is in one, and what goes to a point.
            if (!internal.start_hold.moveBothTo(&internal.end_hold, start.node)) return error.AskGeneric;
            range_boundaries.noteContainer(internal.startNode().?);
        } else try placeEach(internal, if (from != start.node) start.node else null, if (to != end.node) end.node else null);
    }
    internal.start_offset = start.offset;
    internal.end_offset = end.offset;
    internal.around = null;
}

/// The nodes of `place`, each that is not the one it is.
noinline fn placeEach(internal: *InternalState, start: ?*NodeBase, end: ?*NodeBase) error{AskGeneric}!void {
    var ending: [2]*const NodeMemberHold = undefined;
    var ends: usize = 0;
    for ([_]?*NodeBase{ start, end }, [_]*const NodeMemberHold{ &internal.start_hold, &internal.end_hold }) |next, hold| {
        if ((next orelse continue).registeredInstance() == null) return error.AskGeneric;
        ending[ends] = hold;
        ends += 1;
    }
    if (!NodeMemberHold.endPlainly(ending[0..ends])) return error.AskGeneric;
    if (start) |node| {
        invariant.assert(internal.start_hold.moveTo(node), @src());
        range_boundaries.noteContainer(internal.startNode().?);
    }
    if (end) |node| {
        invariant.assert(internal.end_hold.moveTo(node), @src());
        range_boundaries.noteContainer(internal.endNode().?);
    }
}

/// Whether a range that starts in `from` stays on the list of the document it is on when it starts in `node`: that is the node
/// document of where it starts, which adoption keeps so (`updateOwnerDocument`).
inline fn staysListed(internal: *const InternalState, from: *NodeBase, node: *NodeBase) bool {
    const owner = internal.owner_document orelse return false;
    if (debug_checks) {
        invariant.assert((from.nodeDocumentUncounted() orelse return false).registeredInstance() == owner, @src());
        invariant.assert(runtime.SlabAllocator.generationOf(owner) == internal.owner_generation, @src());
    }
    if (from.node_type != NodeBase.DOCUMENT_NODE and node.node_type != NodeBase.DOCUMENT_NODE) return from.documentWordEquals(node);
    return (node.getNodeDocument() orelse return false).registeredInstance() == owner;
}

/// `setBoundary`, by `place`: what it throws, the generic callback throws.
fn moveBoundary(comptime which: Boundary, state: *State, node: *NodeBase, offset: u32) error{AskGeneric}!void {
    const internal = try movable(state);
    if (node.node_type == NodeBase.DOCUMENT_TYPE_NODE or !reaches(node, offset)) return error.AskGeneric;
    const start: Point = .{ .node = internal.start_hold.treeNode() orelse return error.AskGeneric, .offset = internal.start_offset };
    const end: Point = .{ .node = internal.end_hold.treeNode() orelse return error.AskGeneric, .offset = internal.end_offset };
    const point: Point = .{ .node = node, .offset = offset };
    const other = if (which == .start) end else start;
    const both = both: {
        const position = boundary_points.positionInTree(boundary_points.Links, node, offset, other.node, other.offset) orelse break :both true;
        break :both position == (if (which == .start) .after else .before);
    };
    return place(internal, if (which == .start or both) point else start, if (which == .end or both) point else end);
}

/// `moveBoundary` to the point before `node`, or after it, in its parent. With no parent the generic callback throws.
fn moveBeside(comptime which: Boundary, state: *State, node: *NodeBase, comptime side: enum { before, after }) error{AskGeneric}!void {
    const parent = node.parent_node orelse return error.AskGeneric;
    const index = dom.child_index.indexOf(parent, node);
    return moveBoundary(which, state, parent, if (side == .after) index + 1 else index);
}

pub fn direct_setStart(state: *State, node: *NodeBase, offset: u32) error{AskGeneric}!void {
    return moveBoundary(.start, state, node, offset);
}

pub fn direct_setEnd(state: *State, node: *NodeBase, offset: u32) error{AskGeneric}!void {
    return moveBoundary(.end, state, node, offset);
}

pub fn direct_setStartBefore(state: *State, node: *NodeBase) error{AskGeneric}!void {
    return moveBeside(.start, state, node, .before);
}

pub fn direct_setStartAfter(state: *State, node: *NodeBase) error{AskGeneric}!void {
    return moveBeside(.start, state, node, .after);
}

pub fn direct_setEndBefore(state: *State, node: *NodeBase) error{AskGeneric}!void {
    return moveBeside(.end, state, node, .before);
}

pub fn direct_setEndAfter(state: *State, node: *NodeBase) error{AskGeneric}!void {
    return moveBeside(.end, state, node, .after);
}

pub fn direct_selectNode(state: *State, node: *NodeBase) error{AskGeneric}!void {
    const internal: *InternalState = @constCast(Own.ofState(state) orelse return error.AskGeneric);
    const parent = node.parent_node orelse return error.AskGeneric;
    const index = if (debug_checks) placeNow(node) else 0;
    try place(internal, .{ .node = parent, .offset = index }, .{ .node = parent, .offset = index + 1 });
    internal.around = node;
}

/// Debug: `node`'s place among its siblings, by a walk that no test counts.
fn placeNow(node: *const NodeBase) u32 {
    var siblings: u32 = 0;
    var before = node.previousSibling();
    while (before) |sibling| : (before = sibling.previousSibling()) siblings += 1;
    return siblings;
}

pub fn direct_selectNodeContents(state: *State, node: *NodeBase) error{AskGeneric}!void {
    const internal = try movable(state);
    if (node.node_type == NodeBase.DOCUMENT_TYPE_NODE) return error.AskGeneric;
    return place(internal, .{ .node = node, .offset = 0 }, .{ .node = node, .offset = lengthOf(node) });
}

pub fn direct_collapse(state: *State, to_start: ?bool) error{AskGeneric}!void {
    const internal = try movable(state);
    const at: Point = if (to_start orelse false)
        .{ .node = internal.start_hold.treeNode() orelse return error.AskGeneric, .offset = internal.start_offset }
    else
        .{ .node = internal.end_hold.treeNode() orelse return error.AskGeneric, .offset = internal.end_offset };
    return place(internal, at, at);
}

/// "If this's root is not the same as ...'s root, then throw a "WrongDocumentError" DOMException."
fn otherTree() error{WrongDocumentError} {
    return runtime.exception_text.fail(error.WrongDocumentError, "The two are in different trees, so neither comes before the other.");
}

/// The steps of the operations that take a place beside a node: "If parent is null, then throw an "InvalidNodeTypeError" DOMException."
fn noParent() error{InvalidNodeTypeError} {
    return runtime.exception_text.fail(error.InvalidNodeTypeError, "This node has no parent, so there is no place beside it.");
}

/// DOM §5.3 - Range.setStartBefore(node)
/// Sets the start to immediately before the given node
pub fn call_setStartBefore(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    // Step 1: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return noParent();

    // Step 2: If parent is null, throw InvalidNodeTypeError (already checked)

    // Step 3: Set start to boundary point (parent, node's index)
    const index = getChildIndex(parent, node) orelse return error.InvalidStateError;
    try call_setStart(instance, parent, index);
}

/// DOM §5.3 - Range.setStartAfter(node)
/// Sets the start to immediately after the given node
pub fn call_setStartAfter(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    // Step 1: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return noParent();

    // Step 2: If parent is null, throw InvalidNodeTypeError (already checked)

    // Step 3: Set start to boundary point (parent, node's index + 1)
    const index = getChildIndex(parent, node) orelse return error.InvalidStateError;
    try call_setStart(instance, parent, index + 1);
}

/// DOM §5.3 - Range.setEndBefore(node)
/// Sets the end to immediately before the given node
pub fn call_setEndBefore(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    // Step 1: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return noParent();

    // Step 2: If parent is null, throw InvalidNodeTypeError (already checked)

    // Step 3: Set end to boundary point (parent, node's index)
    const index = getChildIndex(parent, node) orelse return error.InvalidStateError;
    try call_setEnd(instance, parent, index);
}

/// DOM §5.3 - Range.setEndAfter(node)
/// Sets the end to immediately after the given node
pub fn call_setEndAfter(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    // Step 1: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return noParent();

    // Step 2: If parent is null, throw InvalidNodeTypeError (already checked)

    // Step 3: Set end to boundary point (parent, node's index + 1)
    const index = getChildIndex(parent, node) orelse return error.InvalidStateError;
    try call_setEnd(instance, parent, index + 1);
}

/// DOM §5.3 - Range.collapse(toStart)
pub fn call_collapse(instance: *runtime.Instance, toStart: webidl.Opt(bool)) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .range);

    const collapse_to_start = if (toStart.was_passed) toStart.value else false;
    if (collapse_to_start) {
        endAt(instance, internal, internal.startNode() orelse return, internal.start_offset);
    } else {
        startAt(instance, internal, internal.endNode() orelse return, internal.end_offset);
    }
}

/// DOM §5.3 - Range.selectNode(node)
/// Selects the entire node and its contents
pub fn call_selectNode(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    // Step 1: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return noParent();

    // Step 2: If parent is null, throw InvalidNodeTypeError (already checked)

    // Step 3: Let index be node's index
    const index = getChildIndex(parent, node) orelse return error.InvalidStateError;

    // Step 4: Set start to boundary point (parent, index)
    try call_setStart(instance, parent, index);

    // Step 5: Set end to boundary point (parent, index + 1)
    try call_setEnd(instance, parent, index + 1);
}

/// DOM §5.3 - Range.selectNodeContents(node)
pub fn call_selectNodeContents(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const previous_start = internal.startNode();
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .range);

    // If node is a doctype, throw InvalidNodeTypeError
    if (baseOf(node).node_type == NodeBase.DOCUMENT_TYPE_NODE) return range_boundaries.doctypeHasNone();

    const length = getNodeLength(node);
    startAt(instance, internal, node, 0);
    endAt(instance, internal, node, length);
    if (node != previous_start) try updateOwnerDocument(instance);
}

/// DOM §5.5 - Range.compareBoundaryPoints(how, sourceRange)
pub fn call_compareBoundaryPoints(instance: *runtime.Instance, how: u16, sourceRange: *runtime.Instance) anyerror!i16 {
    // Step 1: Validate 'how' parameter
    if (how != START_TO_START and how != START_TO_END and how != END_TO_END and how != END_TO_START) {
        return runtime.exception_text.failWith(error.NotSupportedError, "How to compare is one of 0 to 3, the constants of Range, and {d} is not.", .{how});
    }

    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const sourceInternal = getInternal(sourceRange) orelse return error.InvalidStateError;

    // Step 2: Check same root
    const start = internal.startNode() orelse return error.InvalidStateError;
    const sourceStart = sourceInternal.startNode() orelse return error.InvalidStateError;

    // Step 3: Determine boundary points based on 'how'
    const end = internal.endNode() orelse return error.InvalidStateError;
    const sourceEnd = sourceInternal.endNode() orelse return error.InvalidStateError;

    const thisPoint: struct { node: *runtime.Instance, offset: u32 } = switch (how) {
        START_TO_START => .{ .node = start, .offset = internal.start_offset },
        START_TO_END => .{ .node = end, .offset = internal.end_offset },
        END_TO_END => .{ .node = end, .offset = internal.end_offset },
        END_TO_START => .{ .node = start, .offset = internal.start_offset },
        else => return error.NotSupportedError,
    };

    const otherPoint: struct { node: *runtime.Instance, offset: u32 } = switch (how) {
        START_TO_START => .{ .node = sourceStart, .offset = sourceInternal.start_offset },
        START_TO_END => .{ .node = sourceStart, .offset = sourceInternal.start_offset },
        END_TO_END => .{ .node = sourceEnd, .offset = sourceInternal.end_offset },
        END_TO_START => .{ .node = sourceEnd, .offset = sourceInternal.end_offset },
        else => return error.NotSupportedError,
    };

    // Steps 2 and 4: a range's two nodes have one root, so the two points
    // compared have different ones exactly where the two ranges do.
    return switch (positionOf(thisPoint.node, thisPoint.offset, otherPoint.node, otherPoint.offset) orelse return otherTree()) {
        .before => -1,
        .equal => 0,
        .after => 1,
    };
}

// =============================================================================
// Range Content Methods (DOM manipulation)
// =============================================================================

/// A range's boundary points, read once: the algorithms below take their
/// "original" start and end before they mutate anything, and walk subranges
/// that need no Range object of their own.
const Bounds = struct {
    start_node: *runtime.Instance,
    start_offset: u32,
    end_node: *runtime.Instance,
    end_offset: u32,

    fn of(internal: *const InternalState) ?Bounds {
        return .{
            .start_node = internal.startNode() orelse return null,
            .start_offset = internal.start_offset,
            .end_node = internal.endNode() orelse return null,
            .end_offset = internal.end_offset,
        };
    }

    /// The two nodes held for as long as an algorithm works with them: its step that collapses the range lets the range's own holds of
    /// them go.
    const Held = struct {
        start: dom.node_holds.RefHold = .{},
        end: dom.node_holds.RefHold = .{},

        fn release(self: *Held) void {
            self.start.release();
            self.end.release();
        }
    };

    fn hold(self: *const Bounds, held: *Held) void {
        held.start.takeNode(baseOf(self.start_node));
        held.end.takeNode(baseOf(self.end_node));
    }

    /// "A range is collapsed if its start node is its end node and its start
    /// offset is its end offset."
    fn collapsed(self: Bounds) bool {
        return self.start_node == self.end_node and self.start_offset == self.end_offset;
    }
};

/// Where a range's start node and end node meet (DOM 5.5 "get the common
/// ancestor"): `ancestor` is the deepest inclusive ancestor of the start
/// node that is an inclusive ancestor of the end node; `start_child` is the
/// child of `ancestor` that is an inclusive ancestor of the start node (null
/// when the start node is `ancestor`), and `end_child` the same for the end
/// node.
///
/// Every question the contents algorithms ask of the tree follows from it in
/// O(1) - "is originalStartNode an inclusive ancestor of originalEndNode"
/// is `ancestor == start node`, the partially contained children of the
/// common ancestor are `start_child` and `end_child`, and a child of the
/// common ancestor is contained exactly when it lies strictly between them
/// (or past the start offset / before the end offset where a boundary node
/// is the common ancestor itself) - where the steps as written ask an
/// O(depth) ancestor question at each of up to depth parents, per child, per
/// level. Blink walks the same two paths (Range::ProcessContents:
/// HighestAncestorUnderCommonRoot, ChildOfCommonRootBeforeOffset).
const Meeting = struct {
    ancestor: *runtime.Instance,
    start_child: ?*runtime.Instance,
    end_child: ?*runtime.Instance,

    /// Both nodes' depths, then a climb in step: O(depth). Null for nodes in
    /// different trees.
    fn of(start: *runtime.Instance, end: *runtime.Instance) ?Meeting {
        var a = start;
        var b = end;
        var below_a: ?*runtime.Instance = null;
        var below_b: ?*runtime.Instance = null;
        var depth_a = depthOf(start);
        var depth_b = depthOf(end);
        while (depth_a > depth_b) : (depth_a -= 1) {
            below_a = a;
            a = DomTree.parent(a) orelse return null;
        }
        while (depth_b > depth_a) : (depth_b -= 1) {
            below_b = b;
            b = DomTree.parent(b) orelse return null;
        }
        while (a != b) {
            below_a = a;
            below_b = b;
            a = DomTree.parent(a) orelse return null;
            b = DomTree.parent(b) orelse return null;
        }
        return .{ .ancestor = a, .start_child = below_a, .end_child = below_b };
    }

    /// A subrange of a partially contained child: one of its boundary nodes
    /// (`outer`) is that child, an inclusive ancestor of the other - it was
    /// when the level above chose it. Found by climbing from the other node
    /// to it: O(the levels between), so a chain of subranges costs its
    /// depth once per level, not a depth walk per parent. Null when `outer`
    /// is no longer an inclusive ancestor of the other node: script ran
    /// between the levels (an iframe's unload as a node moved, a custom
    /// element reaction) and moved a node off the path.
    fn nested(bounds: Bounds, comptime outer: enum { start, end }) ?Meeting {
        const top = if (outer == .start) bounds.start_node else bounds.end_node;
        var at = if (outer == .start) bounds.end_node else bounds.start_node;
        var below: ?*runtime.Instance = null;
        while (at != top) {
            below = at;
            at = DomTree.parent(at) orelse return null;
        }
        return if (outer == .start)
            .{ .ancestor = top, .start_child = null, .end_child = below }
        else
            .{ .ancestor = top, .start_child = below, .end_child = null };
    }
};

/// The two boundary points as dom.range_contents reads the tree between them; null before the range has any.
fn partOf(internal: *const InternalState) ?dom.range_contents.Part {
    return .{
        .start = internal.start_hold.treeNode() orelse return null,
        .start_offset = internal.start_offset,
        .end = internal.end_hold.treeNode() orelse return null,
        .end_offset = internal.end_offset,
        .around = internal.around,
    };
}

/// The number of ancestors `node` has.
fn depthOf(node: *runtime.Instance) usize {
    var depth: usize = 0;
    var current = DomTree.parent(node);
    while (current) |c| : (current = DomTree.parent(c)) depth += 1;
    return depth;
}

/// A new DocumentFragment "whose node document is range's start node's node
/// document" - a document is its own node document.
fn fragmentFor(start_node: *runtime.Instance) !OwnFragment {
    const node_type = try interfaces.Node.get_nodeType(start_node);
    const document = if (node_type == interfaces.Node.get_DOCUMENT_NODE())
        start_node
    else
        (try interfaces.Node.get_ownerDocument(start_node)) orelse return error.InvalidStateError;
    return .of(try interfaces.Document.call_createDocumentFragment(document));
}

/// "Replace data of node with offset, count, and the empty string."
fn deleteData(node: *runtime.Instance, offset: u32, count: u32) !void {
    try interfaces.CharacterData.call_replaceData(node, offset, count, runtime.DOMString.initEmpty());
}

/// "Pre-insert node into parent before child", at once where nobody is told of it (dom.mutation insertDirectly), else by the steps.
fn insertInto(parent: *runtime.Instance, node: *runtime.Instance, child: ?*runtime.Instance) !void {
    if (dom.node_steps.directWritesNow()) {
        const moved = baseOf(node);
        // A node that goes from one parent to another is garbage in between where nobody holds it. A direct member's node is an
        // argument, which its wrapper holds; one that a range moves may never have had a wrapper.
        const nobodys = moved.subtree_holds == 0;
        if (nobodys) dom.refcount.holderRef(moved);
        defer if (nobodys) dom.refcount.holderDeref(moved);
        if (dom.mutation.insertDirectly(moved, baseOf(parent), if (child) |before| baseOf(before) else null)) |_| return else |_| {}
    }
    _ = try interfaces.Node.call_insertBefore(parent, node, child);
}

/// "Append node to parent", the same way.
fn appendTo(parent: *runtime.Instance, node: *runtime.Instance) !void {
    return insertInto(parent, node, null);
}

/// "Remove node", `parent`'s child, the same way (dom.mutation removeDirectly).
fn removeFrom(parent: *runtime.Instance, node: *runtime.Instance) !void {
    if (dom.node_steps.directWritesNow()) {
        if (dom.mutation.removeDirectly(baseOf(node), baseOf(parent))) |_| return else |_| {}
    }
    _ = try interfaces.Node.call_removeChild(parent, node);
}

/// A clone of the CharacterData node `node` whose data is "the result of
/// substringing data of node with offset and count".
fn cloneWithSubstring(node: *runtime.Instance, offset: u32, count: u32) !*runtime.Instance {
    if (dom.range_contents.clonePartOf(baseOf(node), offset, count)) |clone| return clone.instance();
    const clone = try interfaces.Node.call_cloneNode(node, webidl.Opt(bool).passed(false));
    errdefer dom.node_creation.releaseIfUnwrapped(clone, runtime.SlabAllocator.generationOf(clone));
    var substring = try interfaces.CharacterData.call_substringData(node, offset, count);
    defer substring.deinit(node.ctx.allocator);
    try interfaces.CharacterData.set_data(clone, substring);
    return clone;
}

/// Append to `list` the children of `parent` from `first` (null: none) up to,
/// not including, `stop` (null: to its last child). An error when `stop` is
/// not among them - only possible were the range's start after its end.
fn appendChildrenBetween(allocator: std.mem.Allocator, list: *std.ArrayListUnmanaged(*runtime.Instance), first: ?*runtime.Instance, stop: ?*runtime.Instance) !void {
    var child = first;
    while (child) |c| : (child = DomTree.nextSibling(c)) {
        if (c == stop) return;
        try list.append(allocator, c);
    }
    if (stop != null) return error.InvalidStateError;
}

/// Steps shared by "extract" and "clone the contents" (5-11): the common
/// ancestor, the first and last partially contained children, and the
/// contained children.
const Split = struct {
    first_partially_contained: ?*runtime.Instance,
    last_partially_contained: ?*runtime.Instance,
    contained_children: std.ArrayListUnmanaged(*runtime.Instance),

    fn of(allocator: std.mem.Allocator, bounds: Bounds, meeting: Meeting) !Split {
        // Step 5: "Let commonAncestor be the result of getting the common
        // ancestor of range" - meeting.ancestor.
        const common = meeting.ancestor;

        // Steps 6-7: "If originalStartNode is not an inclusive ancestor of
        // originalEndNode, then set firstPartiallyContainedChild to the first
        // child of commonAncestor that is partially contained in range." A
        // child of commonAncestor is partially contained exactly when it is
        // an inclusive ancestor of one boundary node and not the other:
        // start_child or end_child, the start's first, as a range's start is
        // not after its end.
        const first: ?*runtime.Instance = if (common != bounds.start_node) meeting.start_child else null;

        // Steps 8-9: "If originalEndNode is not an inclusive ancestor of
        // originalStartNode, then set lastPartiallyContainedChild to the last
        // child of commonAncestor that is partially contained in range."
        const last: ?*runtime.Instance = if (common != bounds.end_node) meeting.end_child else null;

        // Step 10: "Let containedChildren be a list of all children of
        // commonAncestor that are contained in range, in tree order." A child
        // c is contained when (c, 0) is after the start - c follows
        // start_child, or, when the start node is commonAncestor, c's index
        // is at least the start offset - and (c, c's length) is before the
        // end: c precedes end_child, or its index is less than the end
        // offset. That is one run of children.
        var contained: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        errdefer contained.deinit(allocator);
        const from = if (first) |f| DomTree.nextSibling(f) else childAt(common, bounds.start_offset);
        const stop = last orelse childAt(common, bounds.end_offset);
        try appendChildrenBetween(allocator, &contained, from, stop);

        // Step 11: "If any member of containedChildren is a doctype, then
        // throw a "HierarchyRequestError" DOMException."
        for (contained.items) |c| {
            if (baseOf(c).node_type == NodeBase.DOCUMENT_TYPE_NODE) {
                return error.HierarchyRequestError;
            }
        }

        return .{
            .first_partially_contained = first,
            .last_partially_contained = last,
            .contained_children = contained,
        };
    }

    fn deinit(self: *Split, allocator: std.mem.Allocator) void {
        self.contained_children.deinit(allocator);
    }
};

/// Where "deleteContents" (steps 5-7) and "extract" (steps 12-14) collapse
/// the range: originalStartNode itself when it is an inclusive ancestor of
/// originalEndNode, else just after its ancestor that is a child of the
/// common ancestor.
fn collapsePoint(bounds: Bounds, meeting: Meeting) struct { node: *runtime.Instance, offset: u32 } {
    // "If originalStartNode is an inclusive ancestor of originalEndNode, then
    // set newNode to originalStartNode and newOffset to originalStartOffset."
    const reference = meeting.start_child orelse return .{ .node = bounds.start_node, .offset = bounds.start_offset };
    // "Otherwise: let referenceNode be originalStartNode. While
    // referenceNode's parent is non-null and is not an inclusive ancestor of
    // originalEndNode: set referenceNode to its parent. Set newNode to the
    // parent of referenceNode, and newOffset to referenceNode's index + 1."
    // The first inclusive ancestor of originalStartNode whose parent is an
    // inclusive ancestor of originalEndNode is the common ancestor's child
    // on its path: start_child.
    return .{ .node = meeting.ancestor, .offset = DomTree.index(reference) + 1 };
}

/// "The nodes that are contained in" the range, "in tree order, omitting any
/// node whose parent is also contained" (deleteContents step 4; the roots of
/// what toString's step 4 reads). A contained node's descendants are all
/// contained, and the nodes partially contained are the ancestors of the
/// boundary nodes below the common ancestor, so the contained nodes whose
/// parent is not contained are children of a partially contained node or of
/// the common ancestor: on the start's side the children after the path to
/// the start (the start node's own from its offset), deepest level first; the
/// common ancestor's contained children (Split's run); on the end's side the
/// children before the path to the end (the end node's own up to its
/// offset), top level first. O(depth + the nodes listed), where a walk
/// asking "contained?" and "partially contained?" of each node pays a depth
/// walk per node.
fn containedRoots(allocator: std.mem.Allocator, bounds: Bounds, meeting: Meeting) !std.ArrayListUnmanaged(*runtime.Instance) {
    var list: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    errdefer list.deinit(allocator);

    // The start's side, when the start node is below the common ancestor.
    if (meeting.start_child) |top| {
        try appendChildrenBetween(allocator, &list, childAt(bounds.start_node, bounds.start_offset), null);
        var at = bounds.start_node;
        while (at != top) : (at = DomTree.parent(at) orelse return error.InvalidStateError) {
            try appendChildrenBetween(allocator, &list, DomTree.nextSibling(at), null);
        }
    }

    // The common ancestor's children.
    const from = if (meeting.start_child) |f| DomTree.nextSibling(f) else childAt(meeting.ancestor, bounds.start_offset);
    const stop = meeting.end_child orelse childAt(meeting.ancestor, bounds.end_offset);
    try appendChildrenBetween(allocator, &list, from, stop);

    // The end's side, top level first: the path from end_child down to the
    // end node, read bottom-up into `path`.
    if (meeting.end_child) |top| {
        var path: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        defer path.deinit(allocator);
        var at = bounds.end_node;
        while (true) : (at = DomTree.parent(at) orelse return error.InvalidStateError) {
            try path.append(allocator, at);
            if (at == top) break;
        }
        var level = path.items.len;
        while (level > 1) {
            level -= 1;
            const parent = path.items[level];
            try appendChildrenBetween(allocator, &list, DomTree.firstChild(parent), path.items[level - 1]);
        }
        try appendChildrenBetween(allocator, &list, DomTree.firstChild(bounds.end_node), childAt(bounds.end_node, bounds.end_offset));
    }
    return list;
}

/// DOM 5.5 "The deleteContents() method steps".
pub fn call_deleteContents(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .contents);
    // Step 2: "Let originalStartNode, originalStartOffset, originalEndNode,
    // and originalEndOffset be this's start node, start offset, end node, and
    // end offset, respectively."
    const bounds = Bounds.of(internal) orelse return error.InvalidStateError;

    // Step 1: "If this is collapsed, then return."
    if (bounds.collapsed()) return;
    var held: Bounds.Held = .{};
    bounds.hold(&held);
    defer held.release();

    // Step 3: "If originalStartNode is originalEndNode and it is a
    // CharacterData node: replace data of originalStartNode with
    // originalStartOffset, originalEndOffset - originalStartOffset, and the
    // empty string; return."
    if (bounds.start_node == bounds.end_node and isCharacterData(bounds.start_node)) {
        return deleteData(bounds.start_node, bounds.start_offset, bounds.end_offset - bounds.start_offset);
    }

    // Step 4: "Let nodesToRemove be a list of all the nodes that are
    // contained in this, in tree order, omitting any node whose parent is
    // also contained in this."
    const allocator = instance.ctx.allocator;
    const meeting = Meeting.of(bounds.start_node, bounds.end_node) orelse return error.InvalidStateError;
    var nodes_to_remove = try containedRoots(allocator, bounds, meeting);
    defer nodes_to_remove.deinit(allocator);

    // Steps 5-7: newNode and newOffset.
    const collapse_to = collapsePoint(bounds, meeting);

    // Step 8: "Set this's start and end to (newNode, newOffset)." Before the
    // removals, as the steps order it: the removals that follow never move
    // that point (it is the common ancestor, past every boundary path, or
    // the start node with every removed child at or after its offset), but
    // script they run (an iframe's unload) sees the range already collapsed.
    startAt(instance, internal, collapse_to.node, collapse_to.offset);
    endAt(instance, internal, collapse_to.node, collapse_to.offset);

    // Step 9: "If originalStartNode is a CharacterData node, then replace data
    // of originalStartNode with originalStartOffset, originalStartNode's
    // length - originalStartOffset, and the empty string."
    if (isCharacterData(bounds.start_node)) {
        try deleteData(bounds.start_node, bounds.start_offset, getNodeLength(bounds.start_node) - bounds.start_offset);
    }

    // Step 10: "For each node of nodesToRemove, in tree order: remove node."
    for (nodes_to_remove.items) |node| {
        const parent = DomTree.parent(node) orelse continue;
        try removeFrom(parent, node);
    }

    // Step 11: "If originalEndNode is a CharacterData node, then replace data
    // of originalEndNode with 0, originalEndOffset, and the empty string."
    if (isCharacterData(bounds.end_node)) {
        try deleteData(bounds.end_node, 0, bounds.end_offset);
    }
}

/// The node after `node` in tree order, below `root`, that is not one of its
/// descendants.
fn nextSkippingChildren(node: *runtime.Instance, root: *runtime.Instance) ?*runtime.Instance {
    var current = node;
    while (current != root) {
        if (DomTree.nextSibling(current)) |next| return next;
        current = DomTree.parent(current) orelse return null;
    }
    return null;
}

/// What a contents algorithm does with the nodes it reaches: DOM 5.5
/// "extract" (move them out, cutting the boundary data) or "clone the
/// contents" (copy them) - Blink's Range::ActionType.
const ContentsAction = enum { extract, clone };

/// How a level finds its common ancestor: the range itself from both
/// boundary nodes; a subrange from the partially contained child that is
/// one of its boundary nodes.
const Nesting = enum { range, first_child, last_child };

/// One level of "extract" or "clone the contents": the range itself, or the
/// subrange of a partially contained child, whose own subrange is the next
/// level. The spec's algorithms recurse here (extract steps 17.3-17.4 and
/// 20.3-20.4; clone the contents steps 14.3-14.4 and 17.3-17.4), once per
/// level between a boundary node and the common ancestor, so they hand the
/// page the native stack's depth; the levels live on the heap instead
/// (`processContents`), each doing its steps in the order the recursion
/// does.
const ContentsLevel = struct {
    bounds: Bounds,
    /// Step 1's fragment: what the level hands back.
    fragment: OwnFragment,
    split: Split,
    /// The clone of the partially contained child whose subrange the level
    /// below is processing: that level's fragment is appended to it (steps
    /// 17.5 / 20.5; 14.4 / 17.4) when it returns.
    clone: ?*runtime.Instance = null,
    /// Where the level resumes: its first partially contained child (steps
    /// 16-17 / 12-14), its contained children and last partially contained
    /// child (18-20 / 15-17), or the return (21 / 18).
    step: enum { first_child, contained, done } = .first_child,
};

/// DOM 5.5 "extract" a live range (`action` .extract) or "clone the
/// contents" of one (.clone), given by its boundary points. `range` is the
/// live range itself, whose start and end extract's step 15 sets; null for
/// a clone.
///
/// The spec's recursion over subranges, run over a heap stack of levels:
/// a partially contained child's subrange is a level pushed where the steps
/// recurse, and the level below it resumes, with that subrange's fragment,
/// where the recursive call returns. Every DOM operation happens in the
/// order the recursion performs it, and each level reads the tree where the
/// recursion does, so the result is the steps' result. Blink's
/// Range::ProcessContents keeps the ancestors of each boundary node in a
/// vector instead of recursing (ProcessAncestorsAndTheirSiblings), and
/// Gecko's nsRange::CutContents / CloneContents walk a RangeSubtreeIterator,
/// rebuilding the clone ancestors from an explicit parent stack
/// (CloneParentsBetween); both visit the levels bottom-up, while these are
/// the spec's own steps.
fn processContents(comptime action: ContentsAction, allocator: std.mem.Allocator, bounds: Bounds, range: ?*runtime.Instance) anyerror!OwnFragment {
    var levels: std.ArrayListUnmanaged(ContentsLevel) = .empty;
    defer {
        for (levels.items) |*level| level.split.deinit(allocator);
        levels.deinit(allocator);
    }
    // An exception leaves each level's fragment to nobody, with what is in it.
    errdefer for (levels.items) |*level| level.fragment.drop();
    if (try enterContentsLevel(action, allocator, &levels, bounds, .range, range)) |fragment| return fragment;

    while (true) {
        const level = &levels.items[levels.items.len - 1];
        switch (level.step) {
            .first_child => {
                level.step = .contained;
                const first = level.split.first_partially_contained orelse continue;
                const start_node = level.bounds.start_node;
                const start_offset = level.bounds.start_offset;
                if (isCharacterData(first)) {
                    // Extract step 16 / clone step 12: firstPartiallyContainedChild
                    // is originalStartNode. "Let clone be a clone of
                    // originalStartNode", holding its data from
                    // originalStartOffset to its end; append it to fragment
                    // (and, extracting, replace that data with the empty
                    // string).
                    // Saturating: script an earlier level ran (a reaction
                    // to a clone) may have shortened the data; replace data
                    // then throws IndexSizeError, as the steps would.
                    const count = getNodeLength(start_node) -| start_offset;
                    const clone = try cloneWithSubstring(start_node, start_offset, count);
                    try appendTo(level.fragment.node, clone);
                    if (action == .extract) try deleteData(start_node, start_offset, count);
                    continue;
                }
                // Steps 17.1-17.2 / 14.1-14.2: "Let clone be a clone of
                // firstPartiallyContainedChild. Append clone to fragment."
                const clone = try interfaces.Node.call_cloneNode(first, webidl.Opt(bool).passed(false));
                try appendTo(level.fragment.node, clone);
                level.clone = clone;
                // Steps 17.3-17.4 / 14.3: the subrange from
                // (originalStartNode, originalStartOffset) to
                // (firstPartiallyContainedChild, its length), processed into
                // a subfragment.
                const sub: Bounds = .{ .start_node = start_node, .start_offset = start_offset, .end_node = first, .end_offset = getNodeLength(first) };
                if (try enterContentsLevel(action, allocator, &levels, sub, .first_child, null)) |subfragment| {
                    // Step 17.5 / 14.4: "Append subfragment to clone."
                    try appendSubfragment(clone, subfragment);
                }
            },
            .contained => {
                level.step = .done;
                const fragment = level.fragment.node;
                // Extract step 18: "For each contained child of
                // containedChildren: append contained child to fragment."
                // Clone step 15: "let clone be a clone of contained child
                // with subtree set to true; append clone to fragment."
                for (level.split.contained_children.items) |child| {
                    const node = if (action == .extract) child else try interfaces.Node.call_cloneNode(child, webidl.Opt(bool).passed(true));
                    try appendTo(fragment, node);
                }
                const last = level.split.last_partially_contained orelse continue;
                const end_node = level.bounds.end_node;
                const end_offset = level.bounds.end_offset;
                if (isCharacterData(last)) {
                    // Extract step 19 / clone step 16: lastPartiallyContainedChild
                    // is originalEndNode. A clone holding its data up to
                    // originalEndOffset, appended to fragment (and, extracting,
                    // that data replaced with the empty string).
                    const clone = try cloneWithSubstring(end_node, 0, end_offset);
                    try appendTo(fragment, clone);
                    if (action == .extract) try deleteData(end_node, 0, end_offset);
                    continue;
                }
                // Steps 20.1-20.2 / 17.1-17.2.
                const clone = try interfaces.Node.call_cloneNode(last, webidl.Opt(bool).passed(false));
                try appendTo(fragment, clone);
                level.clone = clone;
                // Steps 20.3-20.4 / 17.3: the subrange from
                // (lastPartiallyContainedChild, 0) to (originalEndNode,
                // originalEndOffset).
                const sub: Bounds = .{ .start_node = last, .start_offset = 0, .end_node = end_node, .end_offset = end_offset };
                if (try enterContentsLevel(action, allocator, &levels, sub, .last_child, null)) |subfragment| {
                    // Step 20.5 / 17.4.
                    try appendSubfragment(clone, subfragment);
                }
            },
            .done => {
                // Step 21 / 18: "Return fragment" - to the level above, whose
                // clone takes it (17.5 / 20.5; 14.4 / 17.4).
                const fragment = level.fragment;
                level.split.deinit(allocator);
                levels.items.len -= 1;
                if (levels.items.len == 0) return fragment;
                const parent = &levels.items[levels.items.len - 1];
                const clone = parent.clone orelse return error.InvalidStateError;
                parent.clone = null;
                try appendSubfragment(clone, fragment);
            },
        }
    }
}

/// "Append subfragment to clone" (extract steps 17.5 and 20.5, clone the
/// contents steps 14.4 and 17.4): the subfragment's children move into
/// `clone`, and the subfragment itself - empty, in no tree, made for this
/// step alone - lets go of its born reference, so the counts free it (refcount
/// step 7; WebKit's `Ref<DocumentFragment> subfragment` ends at scope exit,
/// Source/WebCore/dom/Range.cpp processContents). Kept, each one was a held
/// node of its document that no one would ever release: since a realm's end
/// frees by counts (step 7b) it kept the whole document alive to the
/// Browser's end (tests/html/editing4_paragraph_test.zig). A wrapped one is
/// its wrapper's (dom.mutation.OwnFragment).
fn appendSubfragment(clone: *runtime.Instance, subfragment: OwnFragment) !void {
    defer subfragment.drop();
    try appendTo(clone, subfragment.node);
}

/// Steps 1-15 of "extract" (1-11 of "clone the contents") for one level.
/// Answers the fragment when the steps return it early (steps 2 and 4);
/// otherwise pushes the level onto `levels`, to resume at its first
/// partially contained child.
fn enterContentsLevel(
    comptime action: ContentsAction,
    allocator: std.mem.Allocator,
    levels: *std.ArrayListUnmanaged(ContentsLevel),
    bounds: Bounds,
    comptime nesting: Nesting,
    range: ?*runtime.Instance,
) anyerror!?OwnFragment {
    // Step 1: "Let fragment be the result of creating a document fragment
    // given range's start node's node document."
    const fragment = try fragmentFor(bounds.start_node);
    errdefer fragment.drop();

    // Step 2: "If range is collapsed, then return fragment."
    if (bounds.collapsed()) return fragment;

    // Step 3: originalStartNode, originalStartOffset, originalEndNode and
    // originalEndOffset are `bounds`.

    // Step 4: "If originalStartNode is originalEndNode and it is a
    // CharacterData node:"
    if (bounds.start_node == bounds.end_node and isCharacterData(bounds.start_node)) {
        const count = bounds.end_offset - bounds.start_offset;
        // Steps 4.1-4.3: a clone holding the substring, appended to fragment.
        const clone = try cloneWithSubstring(bounds.start_node, bounds.start_offset, count);
        try appendTo(fragment.node, clone);
        // Extract step 4.4: "Replace data of originalStartNode with
        // originalStartOffset, originalEndOffset - originalStartOffset, and
        // the empty string." Its live-range steps collapse range.
        if (action == .extract) try deleteData(bounds.start_node, bounds.start_offset, count);
        // Step 4.5 / 4.4: "Return fragment."
        return fragment;
    }

    // Step 5: the common ancestor. A subrange's is the partially contained
    // child it was made for, unless script has moved the path since; then
    // there is no such subrange to process, and the steps' "get the common
    // ancestor" would walk off a root (Gecko's CutContents throws when a
    // mutation invalidates its iterator, ValidateCurrentNode).
    const meeting = switch (nesting) {
        .range => Meeting.of(bounds.start_node, bounds.end_node),
        .first_child => Meeting.nested(bounds, .end),
        .last_child => Meeting.nested(bounds, .start),
    } orelse return error.InvalidStateError;

    // Steps 6-11.
    var split = try Split.of(allocator, bounds, meeting);
    errdefer split.deinit(allocator);

    // Extract steps 12-15: "Set range's start and end to (newNode,
    // newOffset)", before anything moves. Only the range itself: a
    // subrange is a range nothing else can reach, and its own steps read its
    // boundary points (step 3) before they set them.
    if (action == .extract) {
        if (range) |instance| {
            const internal = getInternal(instance) orelse return error.InvalidStateError;
            const point = collapsePoint(bounds, meeting);
            startAt(instance, internal, point.node, point.offset);
            endAt(instance, internal, point.node, point.offset);
        }
    }

    try levels.append(allocator, .{ .bounds = bounds, .fragment = fragment, .split = split });
    return null;
}

/// Extract `instance`: DOM 5.5 "extract" a live range.
fn extractThis(instance: *runtime.Instance, internal: *InternalState) anyerror!OwnFragment {
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .contents);
    const bounds = Bounds.of(internal) orelse return error.InvalidStateError;
    var held: Bounds.Held = .{};
    bounds.hold(&held);
    defer held.release();
    return processContents(.extract, instance.ctx.allocator, bounds, instance);
}

/// DOM 5.5: "The extractContents() method steps are to return the result of
/// extracting this."
pub fn call_extractContents(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return (try extractThis(instance, internal)).node;
}

/// `cloneContents()` where nobody is told of a copy, a direct member (codegen direct_members.zig). A fragment of another realm than the
/// range's gets its wrapper from the generic callback.
pub fn direct_cloneContents(range: *const runtime.Instance) error{AskGeneric}!*NodeBase {
    return clonePlainly(Own.get(@constCast(range)) orelse return error.AskGeneric, range.ctx);
}

/// The contents of the range whose state is `internal`, copied in one pass, in a fragment of the start node's document, which is one of
/// `realm` where one is given (dom.range_contents clonePlain).
fn clonePlainly(internal: *const InternalState, realm: ?runtime.Context) error{AskGeneric}!*NodeBase {
    const held = try contentsToClone(internal);
    if (realm) |of_range| if (held.document.ctx != of_range) return error.AskGeneric;
    return dom.range_contents.clonePlain(held.part, held.document);
}

const Contents = struct { part: dom.range_contents.Part, document: *runtime.Instance };

/// What is in the range whose state is `internal`, and the start node's document; `error.AskGeneric` where only the standard's steps say
/// what a clone of it is.
fn contentsToClone(internal: *const InternalState) error{AskGeneric}!Contents {
    if (!dom.node_steps.directWritesNow()) return error.AskGeneric;
    const part = partOf(internal) orelse return error.AskGeneric;
    return .{ .part = part, .document = (part.start.getNodeDocument() orelse return error.AskGeneric).registeredInstance() orelse return error.AskGeneric };
}

/// DOM 5.5: "The cloneContents() method steps are to return the result of
/// cloning the contents of this."
pub fn call_cloneContents(instance: *runtime.Instance) anyerror!*runtime.Instance {
    if (contentsToClone(Own.get(instance) orelse return error.InvalidStateError)) |held| {
        if (dom.range_contents.clonePlain(held.part, held.document)) |fragment| return fragment.instance() else |_| {}
        if (dom.range_contents.cloneWithSteps(held.part, held.document)) |fragment| return fragment.instance() else |err| if (err != error.AskGeneric) return err;
    } else |_| {}
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const bounds = Bounds.of(internal) orelse return error.InvalidStateError;
    return (try processContents(.clone, instance.ctx.allocator, bounds, null)).node;
}

/// DOM 5.5 "insert" a node into a live range; insertNode(node)'s steps.
pub fn call_insertNode(instance: *runtime.Instance, node: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .contents);
    const start = internal.startNode() orelse return error.InvalidStateError;
    const start_offset = internal.start_offset;
    const start_type = try interfaces.Node.get_nodeType(start);
    // A CDATASection is a Text node too.
    const start_is_text = start_type == interfaces.Node.get_TEXT_NODE() or start_type == interfaces.Node.get_CDATA_SECTION_NODE();

    // Step 1: "If range's start node is a ProcessingInstruction or Comment
    // node, is a Text node whose parent is null, or is node, then throw a
    // "HierarchyRequestError" DOMException."
    if (start_type == interfaces.Node.get_PROCESSING_INSTRUCTION_NODE() or
        start_type == interfaces.Node.get_COMMENT_NODE() or
        (start_is_text and DomTree.parent(start) == null) or
        start == node)
    {
        return error.HierarchyRequestError;
    }

    // Steps 2-4: referenceNode is the start node if it is a Text node,
    // otherwise its child at the start offset, or null.
    var reference: ?*runtime.Instance = if (start_is_text) start else childAt(start, start_offset);

    // Step 5: "Let parent be range's start node if referenceNode is null;
    // otherwise referenceNode's parent."
    const parent = if (reference) |r| DomTree.parent(r) orelse return error.HierarchyRequestError else start;

    // Step 6: "Ensure pre-insert validity of node into parent before
    // referenceNode" - before step 7 splits anything.
    {
        const node_base = dom.instance_bridge.getNodeBase(@ptrCast(node)) orelse return error.InvalidStateError;
        const parent_base = dom.instance_bridge.getNodeBase(@ptrCast(parent)) orelse return error.InvalidStateError;
        const reference_base: ?*dom.NodeBase = if (reference) |r| dom.instance_bridge.getNodeBase(@ptrCast(r)) else null;
        try dom.mutation.ensurePreInsertValidity(node_base, parent_base, reference_base);
    }

    // Step 7: a text that the range begins in is split there, and the node
    // goes before its second part - at
    // offset 0 too, which leaves an empty Text node before the insertion.
    if (start_is_text) reference = try interfaces.Text.call_splitText(start, start_offset);

    // Step 8: "If node is referenceNode, set referenceNode to its next
    // sibling."
    if (reference == node) reference = DomTree.nextSibling(node);

    // Step 9: "If node's parent is non-null, then remove node."
    if (DomTree.parent(node)) |old_parent| try removeFrom(old_parent, node);

    // Step 10: "Let newOffset be parent's length if referenceNode is null;
    // otherwise referenceNode's index."
    var new_offset: u32 = if (reference) |r| DomTree.index(r) else getNodeLength(parent);

    // Step 11: "Increase newOffset by node's length if node is a
    // DocumentFragment node; otherwise 1."
    new_offset += if ((try interfaces.Node.get_nodeType(node)) == interfaces.Node.get_DOCUMENT_FRAGMENT_NODE()) getNodeLength(node) else 1;

    // Step 12: "Pre-insert node into parent before referenceNode."
    try insertInto(parent, node, reference);

    // Step 13: "If range is collapsed, then set range's end to (parent,
    // newOffset)."
    if (internal.startNode() == internal.endNode() and internal.start_offset == internal.end_offset) endAt(instance, internal, parent, new_offset);
}

/// `node`'s child at `index`, or null.
fn childAt(node: *runtime.Instance, index: u32) ?*runtime.Instance {
    return instanceOf(dom.child_index.item(baseOf(node), index));
}

/// DOM 5.5 "The surroundContents(newParent) method steps".
pub fn call_surroundContents(instance: *runtime.Instance, newParent: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const bounds = Bounds.of(internal) orelse return error.InvalidStateError;

    // Step 1: "If a non-Text node is partially contained in this, then throw
    // an "InvalidStateError" DOMException." The partially contained nodes
    // are the inclusive ancestors of either boundary node that are not
    // inclusive ancestors of the other: each boundary node's path up to, and
    // including, the common ancestor's child on it.
    const meeting = Meeting.of(bounds.start_node, bounds.end_node) orelse return error.InvalidStateError;
    for ([_]struct { *runtime.Instance, ?*runtime.Instance }{ .{ bounds.start_node, meeting.start_child }, .{ bounds.end_node, meeting.end_child } }) |side| {
        const top = side[1] orelse continue;
        var node = side[0];
        while (true) : (node = DomTree.parent(node) orelse return error.InvalidStateError) {
            // CDATASection implements Text too (the interface, not just type 3).
            if (!isText(node)) return runtime.exception_text.fail(error.InvalidStateError, "A node that is no text is in the range with a part of it only.");
            if (node == top) break;
        }
    }

    // Step 2: "If newParent is a Document, DocumentType, or DocumentFragment
    // node, then throw an "InvalidNodeTypeError" DOMException."
    const new_parent_type = try interfaces.Node.get_nodeType(newParent);
    if (new_parent_type == interfaces.Node.get_DOCUMENT_NODE() or
        new_parent_type == interfaces.Node.get_DOCUMENT_TYPE_NODE() or
        new_parent_type == interfaces.Node.get_DOCUMENT_FRAGMENT_NODE())
    {
        return runtime.exception_text.fail(error.InvalidNodeTypeError, "A document, a doctype or a fragment cannot be put around what a range holds.");
    }

    // Step 3: "Let fragment be the result of extracting this." It is these steps' own: whether they end or throw, it goes.
    const fragment = try extractThis(instance, internal);
    defer fragment.drop();

    // Step 4: "If newParent has children, then replace all with null within
    // newParent." One tree mutation record for all of them.
    if (DomTree.firstChild(newParent) != null) {
        const new_parent_base = dom.instance_bridge.getNodeBase(@ptrCast(newParent)) orelse return error.InvalidStateError;
        try dom.mutation.replaceAll(@as(?*dom.NodeBase, null), new_parent_base);
    }

    // Step 5: "Insert newParent into this."
    try call_insertNode(instance, newParent);

    // Step 6: "Append fragment to newParent."
    try appendTo(newParent, fragment.node);

    // Step 7: "Select newParent within this."
    try call_selectNode(instance, newParent);
}

/// DOM §5 - Range.cloneRange()
pub fn call_cloneRange(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Create new range with same boundary points
    const newRange = interfaces.Range.init(runtime.allocatorOf(instance), instance.ctx) catch return error.OutOfMemory;
    errdefer runtime.gc.releaseOwned(newRange);

    const newInternal = getInternal(newRange) orelse return error.InvalidStateError;
    if (internal.startNode()) |node| startAt(newRange, newInternal, node, internal.start_offset);
    if (internal.endNode()) |node| endAt(newRange, newInternal, node, internal.end_offset);

    // The clone is a live range too, in the same document.
    if (internal.owner_document) |doc| {
        if (runtime.SlabAllocator.generationOf(doc) == internal.owner_generation) {
            try joinDocument(newInternal, newRange, doc);
        }
    }

    return newRange;
}

// spec: "The detach() method steps are to do nothing" (DOM 5.6).
pub fn call_detach(instance: *runtime.Instance) anyerror!void {
    _ = instance;
    // Historical artifact - does nothing per spec
}

// =============================================================================
// Range Point Methods
// =============================================================================

/// DOM §5 - Range.isPointInRange(node, offset)
pub fn call_isPointInRange(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Step 1: Check if node's root is different from this's root
    const start = internal.startNode() orelse return error.InvalidStateError;
    const positionVsStart = positionOf(node, offset, start, internal.start_offset) orelse return false;

    // Step 2: If node is a doctype, throw error
    if (baseOf(node).node_type == NodeBase.DOCUMENT_TYPE_NODE) return range_boundaries.doctypeHasNone();

    // Step 3: If offset is greater than node's length, throw error
    if (!reaches(baseOf(node), offset)) return range_boundaries.noPlace(offset);

    // Step 4: Check if (node, offset) is before start or after end
    const end = internal.endNode() orelse return error.InvalidStateError;
    if (positionVsStart == .before or (positionOf(node, offset, end, internal.end_offset) orelse return false) == .after) {
        return false;
    }

    return true;
}

/// DOM §5 - Range.comparePoint(node, offset)
pub fn call_comparePoint(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) anyerror!i16 {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Step 1: Check if node's root is different from this's root
    const start = internal.startNode() orelse return error.InvalidStateError;
    const positionVsStart = positionOf(node, offset, start, internal.start_offset) orelse return otherTree();

    // Step 2: If node is a doctype, throw error
    if (baseOf(node).node_type == NodeBase.DOCUMENT_TYPE_NODE) return range_boundaries.doctypeHasNone();

    // Step 3: If offset is greater than node's length, throw error
    if (!reaches(baseOf(node), offset)) return range_boundaries.noPlace(offset);

    // Step 4: If (node, offset) is before start, return -1
    if (positionVsStart == .before) {
        return -1;
    }

    // Step 5: If (node, offset) is after end, return 1
    const end = internal.endNode() orelse return error.InvalidStateError;
    const positionVsEnd = positionOf(node, offset, end, internal.end_offset) orelse return otherTree();
    if (positionVsEnd == .after) {
        return 1;
    }

    return 0;
}

/// DOM §5 - Range.intersectsNode(node)
/// Returns true if the node intersects with the range
pub fn call_intersectsNode(instance: *runtime.Instance, node: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Step 1: Check if node's root is different from this's root
    const start = internal.startNode() orelse return error.InvalidStateError;
    if (getRoot(node) != getRoot(start)) return false;

    // Step 2: Let parent be node's parent
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse {
        // Step 3: If parent is null, return true
        return true;
    };

    // Step 4: Let offset be node's index
    const offset = getChildIndex(parent, node) orelse return false;

    // Step 5: Check if (parent, offset) is before end AND (parent, offset+1) is after start
    const end = internal.endNode() orelse return error.InvalidStateError;

    const beforeEnd = positionOf(parent, offset, end, internal.end_offset) orelse return false;
    const afterStart = positionOf(parent, offset + 1, start, internal.start_offset) orelse return false;

    // Step 5: If (parent, offset) is before end and (parent, offset + 1)
    // is after start, then return true. Both comparisons are strict.
    if (beforeEnd == .before and afterStart == .after) {
        return true;
    }

    // Step 6: Return false.
    return false;
}

// =============================================================================
// CSSOM View Methods (layout-related)
// =============================================================================

/// CSSOM View 9, "Extensions to the Range Interface" - getClientRects():
/// "must return an empty DOMRectList object if the range is not in the
/// document and otherwise a DOMRectList object containing a list of DOMRect
/// objects in content order" - the selected elements' border areas and the
/// selected Text parts (`clientRectsOf`). The list is not live.
/// Spec: https://drafts.csswg.org/cssom-view/#dom-range-getclientrects
pub fn call_getClientRects(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    updateStyleForRead(internal);
    // Most ranges that are asked have a line or two.
    var room: [4]dom.client_rects.Rect = undefined;
    var few: std.heap.BufferFirstAllocator = .init(std.mem.asBytes(&room), instance.ctx.allocator);
    const rects = try clientRectsOf(internal, few.allocator());
    defer few.allocator().free(rects);
    const list = interfaces.DOMRectList.init(runtime.allocatorOf(instance), instance.ctx) catch return error.OutOfMemory;
    if (rects.len == 0) return list;
    errdefer runtime.gc.releaseOwned(list);
    dom.rect_lists.fill(list, rects) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidStateError,
    };
    return list;
}

/// CSSOM View 9 - getBoundingClientRect(), "the result of the following
/// algorithm" (steps 1-4). [NewObject]: a new DOMRect per call, not live.
/// Spec: https://drafts.csswg.org/cssom-view/#dom-range-getboundingclientrect
pub fn call_getBoundingClientRect(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    updateStyleForRead(internal);
    // Step 1: "Let list be the result of invoking getClientRects() on the
    // same range this method was invoked on." Its rects: the DOMRectList
    // object itself is never seen here.
    const list = try clientRectsOf(internal, instance.ctx.allocator);
    defer instance.ctx.allocator.free(list);
    // Steps 2-4: the empty list's zero rect, the first rect when every rect
    // has a zero width or height, else the union of the others.
    const rect = dom.client_rects.boundingRect(list);
    return interfaces.DOMRect.call_constructor(
        instance.ctx,
        webidl.Opt(f64).passed(rect.x),
        webidl.Opt(f64).passed(rect.y),
        webidl.Opt(f64).passed(rect.width),
        webidl.Opt(f64).passed(rect.height),
    ) catch return error.OutOfMemory;
}

/// The style update a CSSOM View read makes first, as Element's reads do
/// (dom.style.engine.updateStyleForRead). Blink's Range::getClientRects and
/// Range::BoundingRect update the range's owner document
/// (owner_document_->UpdateStyleAndLayout), so this updates the document the
/// range is registered with, through its document element.
fn updateStyleForRead(internal: *InternalState) void {
    const document = internal.owner_document orelse return;
    const element = (interfaces.Document.get_documentElement(document) catch null) orelse return;
    dom.style.engine.updateStyleForRead(element);
}

/// The rects of CSSOM View 9's getClientRects() list for the range whose
/// state is `internal`, in content order, owned by the caller
/// (html.range_rects). "must return an empty DOMRectList object if the range is
/// not in the document": nothing in a tree whose root is no document is
/// rendered. With no renderer nothing has a rect.
fn clientRectsOf(internal: *InternalState, allocator: std.mem.Allocator) ![]const dom.client_rects.Rect {
    const start = internal.startNode() orelse return &.{};
    const end = internal.endNode() orelse return &.{};
    if (!(interfaces.Node.get_isConnected(start) catch false)) return &.{};
    return @import("html").range_rects.of(start, internal.start_offset, end, internal.end_offset, allocator);
}

/// HTML 8.5.7 - Range.createContextualFragment(string): `string` parsed as a
/// fragment in the context of this range's start node, with the Fragment
/// scripting mode - its scripts run when the fragment is inserted.
///
/// Spec: https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#dom-range-createcontextualfragment
pub fn call_createContextualFragment(instance: *runtime.Instance, string: typedefs.TrustedHTMLOrDOMString) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const allocator = instance.ctx.allocator;
    const parser_options = @import("html").parser_options;

    // Step 1: "Let node be this's start node."
    const node = internal.startNode() orelse return error.InvalidStateError;

    // Step 2: "Let (compliantString, compliantOptions) be the result of
    // invoking the get trusted type compliant input algorithm with this's
    // relevant global object, string, a new SetHTMLUnsafeOptions dictionary
    // whose runScripts member is set to true and whose other members are set
    // to their default values, "Range createContextualFragment", node's node
    // document's type, and false." A default policy can turn runScripts off.
    const node_document = if (node.stateAs(interfaces.Document.State) != null) node else try interfaces.Node.get_ownerDocument(node);
    const is_xml = if (node_document) |d| document_internals.getDocumentType(d) == .xml else false;
    const options = try parser_options.ParserOptions.fromDictionary(instance.ctx, null, true);
    const compliant_input = try parser_options.compliantInput(allocator, dom.trusted_types.relevantGlobalOf(instance), dom.trusted_types.inputFrom(string), options, "Range createContextualFragment", if (is_xml) .xml else .html, false);
    const compliant = compliant_input.html;
    defer allocator.free(compliant);
    var compliant_options = compliant_input.options;
    defer compliant_options.deinit();

    // Steps 3-5: "Let element be null. If node implements Element, set
    // element to node. Otherwise, if node implements Text or Comment, set
    // element to node's parent element."
    var element: ?*runtime.Instance = null;
    if (node.stateAs(interfaces.Element.State) != null) {
        element = node;
    } else if (node.stateAs(interfaces.Text.State) != null or node.stateAs(interfaces.Comment.State) != null) {
        element = try interfaces.Node.get_parentElement(node);
    }

    // Step 6: "If element is null or all of the following are true -
    // element's node document is an HTML document, element's local name is
    // "html", and element's namespace is the HTML namespace - then set
    // element to the result of creating an element given this's node
    // document, "body", and the HTML namespace." A range has no node
    // document of its own: its start node's is the one it lives in (Blink's
    // Range::owner_document_).
    const html_namespace = "http://www.w3.org/1999/xhtml";
    const replace = if (element) |value| blk: {
        const document = (try interfaces.Node.get_ownerDocument(value)) orelse break :blk false;
        if (document_internals.getDocumentType(document) != .html) break :blk false;
        const names = dom.node_creation.elementNames(value) orelse break :blk false;
        const namespace = names.namespace orelse break :blk false;
        break :blk std.mem.eql(u8, names.local_name, "html") and std.mem.eql(u8, namespace, html_namespace);
    } else true;
    var created: ?*runtime.Instance = null;
    defer if (created) |body| dom.node_creation.destroyUninserted(body);
    if (replace) {
        const document = if (node.stateAs(interfaces.Document.State) != null)
            node
        else
            (try interfaces.Node.get_ownerDocument(node)) orelse return error.InvalidStateError;
        created = try interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned(html_namespace), runtime.DOMString.initInterned("body"), .notPassed());
        element = created;
    }

    // Step 7: "Return the result of invoking the fragment parsing algorithm
    // steps given element, compliantString, compliantOptions, and Legacy."
    // The body made in step 6 is only the context: nothing keeps it.
    const fragment = try @import("html").html_insertion.legacyFragmentParsingAlgorithmSteps(element.?, compliant, &compliant_options);
    errdefer dom.node_creation.destroyUninserted(fragment);
    try unwrapContextualFragment(fragment);
    return fragment;
}

/// Browser compatibility beyond HTML 8.5.7's fragment-parsing return step.
/// Aligned stable WPT 5d23b743bb: Chrome 4/4 strips nested html/head/body,
/// Firefox 1/4 keeps them, Safari 27 2/4 strips only the outer wrappers.
/// Aligned experimental 64f13635ce: Chrome 158 and Safari 254 preview 4/4,
/// Firefox 160 1/4. Safari ships WebKit 317962@main (bug 320228), joining
/// Blink's recursive stripping. No newer specification changes this rule.
/// https://commits.webkit.org/317962@main
///
/// Remove wrappers at the fragment frontier, revisiting their promoted
/// children. Ordinary elements and foreign namespaces retain their trees;
/// this iterative walk also avoids a stack limit on nested XML wrappers.
fn unwrapContextualFragment(fragment: *runtime.Instance) !void {
    // The HTML tree builder already discards these wrapper tokens. Only
    // XML fragments can reach this compatibility step with them intact.
    const document = (try interfaces.Node.get_ownerDocument(fragment)) orelse return;
    if (document_internals.getDocumentType(document) == .html) return;
    var next = try interfaces.Node.get_firstChild(fragment);
    while (next) |child| {
        const following = try interfaces.Node.get_nextSibling(child);
        const names = dom.node_creation.elementNames(child);
        const unwrap = if (names) |name|
            std.mem.eql(u8, name.namespace orelse "", "http://www.w3.org/1999/xhtml") and
                (std.mem.eql(u8, name.local_name, "html") or std.mem.eql(u8, name.local_name, "head") or std.mem.eql(u8, name.local_name, "body"))
        else
            false;
        if (!unwrap) {
            next = following;
            continue;
        }
        const first = try interfaces.Node.get_firstChild(child);
        while (try interfaces.Node.get_firstChild(child)) |promoted| {
            _ = try interfaces.Node.call_insertBefore(fragment, promoted, child);
        }
        _ = try interfaces.Node.call_removeChild(fragment, child);
        next = first orelse following;
    }
}

/// DOM 5.5 - the stringifier steps (Range.toString())
/// Returns the data of the range's Text nodes.
///
/// Offsets are code units (DOM 4.10): the boundary pieces are CharacterData's
/// substring data, and every piece is concatenated as code units - a pair
/// split across two Text nodes is one pair in the result (infra.wtf8).
///
/// "A Text node" includes a CDATASection, which inherits Text - as Blink's
/// Range::toString (kTextNode or kCdataSectionNode), Gecko's
/// nsRange::ToString (GetAsText) and WebKit's Range::toString read it.
pub fn toString(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]const u8 {
    if (partOf(Own.get(instance) orelse return error.InvalidStateError)) |part| if (dom.range_contents.Joined.of(part)) |joined| {
        const text = try allocator.alloc(u8, joined.len());
        return joined.copy(text);
    };
    // A pair of surrogates is cut in two, or two texts have half of one each: a half has bytes of its own.
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const bounds = Bounds.of(internal) orelse return error.InvalidStateError;
    const start = bounds.start_node;
    const end = bounds.end_node;

    // Step 1: "Let s be the empty string."
    var result: std.ArrayListUnmanaged(u8) = .empty;
    errdefer result.deinit(allocator);

    const Pieces = struct {
        /// Append `count` code units of `node`'s data from `offset`.
        fn appendSubstring(gpa: std.mem.Allocator, list: *std.ArrayListUnmanaged(u8), node: *runtime.Instance, offset: u32, count: u32) !void {
            var piece = try interfaces.CharacterData.call_substringData(node, offset, count);
            defer piece.deinit(node.ctx.allocator);
            try @import("infra").wtf8.appendJoined(gpa, list, piece.asSlice());
        }

        fn appendData(gpa: std.mem.Allocator, list: *std.ArrayListUnmanaged(u8), node: *runtime.Instance) !void {
            var data = try interfaces.CharacterData.get_data(node);
            defer data.deinit(node.ctx.allocator);
            try @import("infra").wtf8.appendJoined(gpa, list, data.asSlice());
        }
    };

    // Step 2: "If this's start node is this's end node and it is a Text
    // node, then return the substring of that Text node's data beginning at
    // this's start offset and ending at this's end offset."
    if (start == end and isText(start)) {
        try Pieces.appendSubstring(allocator, &result, start, bounds.start_offset, bounds.end_offset -| bounds.start_offset);
        return result.toOwnedSlice(allocator);
    }

    // Step 3: "If this's start node is a Text node, then append the
    // substring of that node's data from this's start offset until the end
    // to s."
    if (isText(start)) {
        const length = try interfaces.CharacterData.get_length(start);
        try Pieces.appendSubstring(allocator, &result, start, bounds.start_offset, length -| bounds.start_offset);
    }

    // Step 4: "Append the concatenation of the data of all Text nodes that
    // are contained in this, in tree order, to s." They are the Text
    // inclusive descendants of the contained nodes whose parent is not
    // contained, each subtree walked in tree order on the heap's terms - a
    // loop over parents and siblings, no native frame per level.
    const meeting = Meeting.of(start, end) orelse return error.InvalidStateError;
    var roots = try containedRoots(allocator, bounds, meeting);
    defer roots.deinit(allocator);
    for (roots.items) |root| {
        var node: ?*runtime.Instance = root;
        while (node) |n| {
            if (isText(n)) try Pieces.appendData(allocator, &result, n);
            node = DomTree.firstChild(n) orelse nextSkippingChildren(n, root);
        }
    }

    // Step 5: "If this's end node is a Text node, then append the substring
    // of that node's data from its start until this's end offset to s."
    if (isText(end)) {
        try Pieces.appendSubstring(allocator, &result, end, 0, bounds.end_offset);
    }

    // Step 6: "Return s."
    return result.toOwnedSlice(allocator);
}

/// Is `node` a Text node - an exclusive Text node or a CDATASection?
fn isText(node: *runtime.Instance) bool {
    const node_type = baseOf(node).node_type;
    return node_type == NodeBase.TEXT_NODE or node_type == NodeBase.CDATA_SECTION_NODE;
}

// =============================================================================
// Stringifier (serialize -> toString mapping)
// =============================================================================

/// `toString()`, a direct member (codegen direct_members.zig): the binding has room for a text that is not very long.
pub fn direct_serialize(state: *const State) error{AskGeneric}!dom.range_contents.Joined {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    return dom.range_contents.Joined.of(partOf(internal) orelse return error.AskGeneric) orelse error.AskGeneric;
}

/// Stringifier - called by interface as "serialize" (mapped from toString in WebIDL)
pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    return try toString(instance, instance.ctx.allocator);
}

// =============================================================================
// The live-range steps of the mutation algorithms (dom.range_boundaries)
// =============================================================================

/// dom.range_boundaries: this range's boundary points, as they are.
fn livePoints(instance: *runtime.Instance) ?range_boundaries.LivePoints {
    const internal = getInternal(instance) orelse return null;
    return .{
        .start_container = internal.startNode(),
        .start_offset = internal.start_offset,
        .end_container = internal.endNode(),
        .end_offset = internal.end_offset,
        .selected = internal.selection != null,
    };
}

/// dom.range_boundaries: the walk goes on to the next range with an end in one of `nodes`. (Every link on a document's list is a Range's: `joinDocument`.)
fn nextIn(walk: *document_internals.LiveObjects.Walk, nodes: []const *runtime.Instance) ?*runtime.Instance {
    return switch (nodes.len) {
        0 => null,
        inline 1...range_boundaries.Places.most => |n| nextInOf(n, walk, nodes[0..n]),
        else => invariant.fail(@src(), "a pass over ranges was given more nodes than Places holds"),
    };
}

/// A page can have thousands of ranges that are gone by here: the walk's place is written once, and a range that starts and ends in one node, as nearly all do, is
/// compared once.
noinline fn nextInOf(comptime n: usize, walk: *document_internals.LiveObjects.Walk, nodes: *const [n]*runtime.Instance) ?*runtime.Instance {
    const at = nodes.*;
    var next = walk.next;
    while (next) |link| {
        next = link.next;
        const internal: *const InternalState = @alignCast(@fieldParentPtr("link", link));
        const start = internal.startNode();
        const end = internal.endNode();
        const is_there = here: {
            inline for (at) |node| if (start == node) break :here true;
            if (start != end) inline for (at) |node| if (end == node) break :here true;
            break :here false;
        };
        if (!is_there) continue;
        walk.next = next;
        dom.work_counts.add(.live_visits);
        const entry = link.entry;
        if (comptime @import("builtin").is_test) walk.stepped();
        return entry;
    }
    walk.next = null;
    return null;
}

/// dom.range_boundaries: set the start boundary point (a live-range step).
/// Spec: https://dom.spec.whatwg.org/#concept-range-start
fn setStartBoundary(instance: *runtime.Instance, container: *runtime.Instance, offset: u32) void {
    const internal = getInternal(instance) orelse return;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .tree);
    startAt(instance, internal, container, offset);
}

/// dom.range_boundaries: set the end boundary point (a live-range step).
/// Spec: https://dom.spec.whatwg.org/#concept-range-end
fn setEndBoundary(instance: *runtime.Instance, container: *runtime.Instance, offset: u32) void {
    const internal = getInternal(instance) orelse return;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .tree);
    endAt(instance, internal, container, offset);
}

/// dom.range_boundaries: update the start offset (a live-range step).
fn setStartOffset(instance: *runtime.Instance, offset: u32) void {
    const internal = getInternal(instance) orelse return;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .tree);
    internal.start_offset = offset;
}

/// dom.range_boundaries: update the end offset (a live-range step).
fn setEndOffset(instance: *runtime.Instance, offset: u32) void {
    const internal = getInternal(instance) orelse return;
    const before = selectedBoundaries(internal);
    defer notifySelection(instance, internal, before, .tree);
    internal.end_offset = offset;
}

/// Check if range intersects with node (non-throwing helper)
pub fn intersectsNode(instance: *runtime.Instance, node: *runtime.Instance) !bool {
    return try call_intersectsNode(instance, node);
}

/// Check if range fully contains node
pub fn containsNode(instance: *runtime.Instance, node: *runtime.Instance) !bool {
    const internal = getInternal(instance) orelse return false;

    const start = internal.startNode() orelse return false;
    const end = internal.endNode() orelse return false;

    // Check if node's root is the same as range's root
    const nodeRoot = getRoot(node);
    const thisRoot = getRoot(start);
    if (nodeRoot != thisRoot) {
        return false;
    }

    // Node must be a descendant of or equal to both start and end containers
    // For a node to be fully contained:
    // 1. Its start boundary must be at or after range start
    // 2. Its end boundary must be at or before range end

    // Simplified: check if node is between start and end
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return false;
    _ = parent;
    _ = end;

    // TODO: Implement proper boundary comparison
    return false;
}
