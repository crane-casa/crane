//! Implementation for NodeIterator interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-nodeiterator
//! WHATWG DOM Standard §6.2
//!
//! NodeIterator objects can be used to filter and traverse node trees.
//! They maintain a reference pointer that moves through the tree as you
//! call nextNode() and previousNode().
//!
//! Migrated from: webidl/src/dom/NodeIterator.zig

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const NodeIterator = interfaces.NodeIterator;

// Import DOM module for tree navigation via NodeBase
const dom_module = @import("dom");
const NodeMemberHold = dom_module.node_holds.NodeMemberHold;
const instance_bridge = dom_module.instance_bridge;
const NodeBase = dom_module.tree_helpers.NodeBase;
const document_internals = dom_module.document_internals;
const node_filter = @import("node_filter");
const traversal = dom_module.traversal;

pub const State = NodeIterator.State;
const Own = runtime.OwnState(State, InternalState);

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
    /// The filter threw, and its exception has been rethrown (filter step 8).
    ExceptionPending,
};

/// NodeFilter constants per DOM spec
/// https://dom.spec.whatwg.org/#interface-nodefilter
pub const NodeFilter = struct {
    // Filter return values
    pub const FILTER_ACCEPT: u16 = 1;
    pub const FILTER_REJECT: u16 = 2;
    pub const FILTER_SKIP: u16 = 3;

    // whatToShow bitmask constants
    pub const SHOW_ALL: u32 = 0xFFFFFFFF;
    pub const SHOW_ELEMENT: u32 = 0x1;
    pub const SHOW_ATTRIBUTE: u32 = 0x2;
    pub const SHOW_TEXT: u32 = 0x4;
    pub const SHOW_CDATA_SECTION: u32 = 0x8;
    pub const SHOW_ENTITY_REFERENCE: u32 = 0x10; // Historical
    pub const SHOW_ENTITY: u32 = 0x20; // Historical
    pub const SHOW_PROCESSING_INSTRUCTION: u32 = 0x40;
    pub const SHOW_COMMENT: u32 = 0x80;
    pub const SHOW_DOCUMENT: u32 = 0x100;
    pub const SHOW_DOCUMENT_TYPE: u32 = 0x200;
    pub const SHOW_DOCUMENT_FRAGMENT: u32 = 0x400;
    pub const SHOW_NOTATION: u32 = 0x800; // Historical

    /// Check if a node type is shown according to whatToShow bitmask
    /// node_type_minus_one is (nodeType - 1) to get the bit position
    pub fn isNodeTypeShown(what_to_show: u32, node_type_minus_one: u8) bool {
        const bit: u32 = @as(u32, 1) << @intCast(node_type_minus_one);
        return (what_to_show & bit) != 0;
    }
};

/// Direction for traverse algorithm
pub const Direction = enum { next, previous };

/// Internal state for NodeIterator
/// Spec: https://dom.spec.whatwg.org/#concept-nodeiterator-state
pub const InternalState = struct {
    /// In the iterator's own State (runtime.OwnState), as a tree walker's is.
    pub const embedded_in_state = true;

    /// Bitmask indicating which node types to show
    what_to_show: u32 = NodeFilter.SHOW_ALL,

    /// Whether the pointer is before the reference node, and before the
    /// candidate.
    pointer_before_reference: bool = true,
    pointer_before_candidate: bool = false,

    /// Active flag to prevent recursive invocations
    active_flag: bool = false,

    /// Optional filter callback
    /// Stored as opaque to support WebIDL callback interface
    filter: ?*anyopaque = null,

    /// The document whose iterator list holds this iterator, and its slab
    /// generation when it joined. The list is walked by every node removal
    /// (the NodeIterator pre-removing steps), so a freed iterator must leave
    /// it - but only if that document is still the object at that address.
    document: ?*runtime.Instance = null,
    document_generation: u64 = 0,
    link: document_internals.LiveObjects.Link = .{},

    /// The iterator's root, which never changes, the reference node it
    /// stands at, and the candidate of a step that runs; and what keeps them,
    /// for the iterator and for script (GitHub #785): one counted reference on
    /// each, named to
    /// the collector (`traceHeldNodes`), so an iterator script holds keeps
    /// them, and through them their tree and document. A step is a few
    /// counts; nothing is written on the iterator's wrapper, and no wrapper
    /// is made for a node. WebKit: NodeIteratorBase's `const Ref<Node>
    /// m_root` (Source/WebCore/dom/Traversal.h), NodeIterator's two
    /// NodePointers `RefPtr<Node> node` (dom/NodeIterator.h) and
    /// JSNodeIterator::visitAdditionalChildrenInGCThread; Blink traces
    /// `Member<Node>`s (NodeIterator::Trace: reference_node_ and
    /// candidate_node_). They were bare pointers once, and `root` read a
    /// freed node once its tree was collected (lane ownerdoc, crane/od-node-
    /// iterator-keeps-its-nodes.html), then an edge from the wrapper each.
    root_hold: NodeMemberHold = .{},
    reference_hold: NodeMemberHold = .{},
    candidate_hold: NodeMemberHold = .{},

    /// runtime.VTable.ends_plainly: it has no filter: `deinit` would find its
    /// holds and its place in its document's list and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "what_to_show", "pointer_before_reference", "pointer_before_candidate", "active_flag", "filter", "document", "document_generation", "link", "root_hold", "reference_hold", "candidate_hold" });
        }
        const self: *const InternalState = &state._embedded;
        // (A candidate is there while a step runs.)
        return self.filter == null and self.candidate_hold.hold.node == null and NodeMemberHold.may_end_plainly;
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void {
        const self: *InternalState = &state._embedded;
        self.leaveDocument();
        self.root_hold.letBothGo(&self.reference_hold, queue);
    }

    /// Out of its document's list, unless the document has gone.
    fn leaveDocument(self: *InternalState) void {
        const document = self.document orelse return;
        self.document = null;
        if (self.document_generation != 0 and runtime.SlabAllocator.generationOf(document) == self.document_generation)
            document_internals.LiveObjects.leave(&self.link);
    }

    /// VTable.trace_held_nodes: what the iterator's wrapper keeps - its root,
    /// its reference and candidate, and its NodeFilter callback (lane rc9,
    /// item 15).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = Own.get(instance) orelse return;
        internal.root_hold.trace(tracer);
        internal.reference_hold.trace(tracer);
        internal.candidate_hold.trace(tracer);
        node_filter.trace(tracer, internal.filter);
    }
};

fn getInternal(instance: *runtime.Instance) *InternalState {
    return Own.get(instance) orelse invariant.fail(@src(), "a NodeIterator without its state");
}

/// The edges an engine that traces no held node keeps in the holds' place
/// (`NodeMemberHold`).
///
/// Reference and candidate are separate node pointers. The pre-removing
/// steps adjust both, and leave both untouched when an inclusive ancestor
/// of root is removed. A temporary Owned root keeps the original filtered
/// node across script even when the candidate is adjusted to another node.
const root_slot: engine.TracedSlot = .{ .name = "root" };
const reference_slot: engine.TracedSlot = .{ .name = "reference" };
const candidate_slot: engine.TracedSlot = .{ .name = "candidate" };

/// Set `instance`'s reference to `node`, and keep it.
fn setReference(instance: *runtime.Instance, internal: *InternalState, node: ?*runtime.Instance) void {
    internal.reference_hold.set(instance, node, reference_slot);
}

/// The in-flight node pointer is kept as the reference is. Removals may move
/// it while a filter runs; clear it on every traverse exit.
fn setCandidate(instance: *runtime.Instance, internal: *InternalState, node: ?*runtime.Instance) void {
    internal.candidate_hold.set(instance, node, candidate_slot);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Document sets a new iterator up through dom.traversal.
    traversal.installNodeIterator(.{ .set_up = &setUp, .pre_remove = &preRemoveSteps });
}

/// What an iterator may be given at construction (`initWith`): the root and whatToShow of a createNodeIterator() with no filter
/// (dom.traversal.Walk), and the document that lists it.
pub const construction_args = .{ "walk", "document" };

/// The iterator's own construction steps, and with `walk` steps 2 to 4 of createNodeIterator() in the same writes, as a tree walker's.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = Own.createFor(StateType, instance);
    if (comptime !@hasField(@TypeOf(args), "walk")) {
        internal.* = .{};
        return;
    }
    // Steps 3 and 4: "Set iterator's pointer before reference to true.", "Set iterator's whatToShow to whatToShow."
    internal.* = .{ .what_to_show = args.walk.what_to_show };
    errdefer Own.remove(instance);
    try enlist(instance, internal, args.document);
    // Step 2: "Set iterator's root and iterator's reference to root."
    internal.root_hold.takeBoth(&internal.reference_hold, instance, args.walk.root, root_slot, reference_slot);
}

/// `document` lists `instance`, and is recorded so that the iterator can leave the list when it is freed.
inline fn enlist(instance: *runtime.Instance, internal: *InternalState, document: *runtime.Instance) !void {
    try document_internals.registerNodeIterator(document, instance, &internal.link);
    internal.document = document;
    internal.document_generation = runtime.SlabAllocator.generationOf(document);
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.leaveDocument();
    // One freed unwrapped lets go of the filter that waits for its
    // wrapper (node_filter.store).
    engine.forgetUnwrappedTracedOwner(instance);
    internal.root_hold.release(instance, root_slot);
    internal.reference_hold.release(instance, reference_slot);
    internal.candidate_hold.release(instance, candidate_slot);
    node_filter.release(internal.filter);
    internal.filter = null;
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// `dom.traversal`'s NodeIterator set-up: createNodeIterator() steps 2-5, and
/// the document whose iterator list this iterator is joining.
fn setUp(
    instance: *runtime.Instance,
    root: *NodeBase,
    what_to_show: u32,
    filter: ?runtime.BorrowedCallbackInterface,
    document: *runtime.Instance,
) anyerror!void {
    const internal = getInternal(instance);
    // Step 2: "Set iterator's root and iterator's reference to root."
    internal.root_hold.takeBoth(&internal.reference_hold, instance, root, root_slot, reference_slot);
    // Step 3: "Set iterator's pointer before reference to true."
    internal.pointer_before_reference = true;
    // Step 4: "Set iterator's whatToShow to whatToShow."
    internal.what_to_show = what_to_show;
    // Step 5: "Set iterator's filter to filter."
    if (filter != null) internal.filter = try node_filter.store(runtime.allocatorOf(instance), instance, filter);
    try enlist(instance, internal, document);
}

// ============================================================================
// Getters
// ============================================================================

/// DOM §6.2 - NodeIterator.root
/// Returns the root node: the one the iterator holds, so the same object at
/// every read ([SameObject]).
pub fn get_root(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // Null only once a realm's end freed the node: a teardown net.
    return getInternal(instance).root_hold.get() orelse error.InvalidStateError;
}

/// DOM §6.2 - NodeIterator.referenceNode
/// Returns the current reference node
pub fn get_referenceNode(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // Null only once a realm's end freed the node: a teardown net.
    return getInternal(instance).reference_hold.get() orelse error.InvalidStateError;
}

// What a page reads of an iterator, as direct members (codegen direct_members.zig): of the iterator's State alone.

fn directState(state: *const State) error{AskGeneric}!*const InternalState {
    return Own.ofState(state) orelse error.AskGeneric;
}

pub fn direct_root(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    return (try directState(state)).root_hold.get() orelse error.AskGeneric;
}

pub fn direct_referenceNode(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    return (try directState(state)).reference_hold.get() orelse error.AskGeneric;
}

pub fn direct_pointerBeforeReferenceNode(state: *const State) error{AskGeneric}!bool {
    return (try directState(state)).pointer_before_reference;
}

/// DOM §6.2 - NodeIterator.pointerBeforeReferenceNode
/// Returns true if pointer is before the reference node
pub fn get_pointerBeforeReferenceNode(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance);
    return internal.pointer_before_reference;
}

/// DOM §6.2 - NodeIterator.whatToShow
/// Returns the whatToShow bitmask
pub fn get_whatToShow(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance);
    return internal.what_to_show;
}

/// DOM §6.2 - NodeIterator.filter
/// The filter: the object createNodeIterator() was given, or null for none.
pub fn get_filter(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    const internal = getInternal(instance);
    return node_filter.fromStored(instance.ctx, internal.filter);
}

// ============================================================================
// Navigation methods
// ============================================================================

/// DOM §6.2 - NodeIterator.nextNode()
/// Returns the next node in the iteration, or null if none
/// Spec: https://dom.spec.whatwg.org/#dom-nodeiterator-nextnode
pub fn call_nextNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    // Returns the result of traversing: a node, or null when the iterator
    // has run off the end of its root.
    return try traverse(instance, .next);
}

pub fn direct_nextNode(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.next, state);
}

/// DOM §6.2 - NodeIterator.previousNode()
/// Returns the previous node in the iteration, or null if none
/// Spec: https://dom.spec.whatwg.org/#dom-nodeiterator-previousnode
pub fn call_previousNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    // Returns the result of traversing: a node, or null when the iterator
    // has run off the end of its root.
    return try traverse(instance, .previous);
}

pub fn direct_previousNode(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.previous, state);
}

/// DOM §6.2 - NodeIterator.detach()
/// Legacy method - does nothing (functionality removed, kept for compatibility)
/// Spec: https://dom.spec.whatwg.org/#dom-nodeiterator-detach
pub fn call_detach(instance: *runtime.Instance) anyerror!void {
    _ = instance;
    // Do nothing per spec - method is a no-op for compatibility
}

// ============================================================================
// Internal algorithms
// ============================================================================

/// A node and on which side of it an iterator stands: its reference and pointer before reference.
const Point = struct {
    node: *NodeBase,
    before: bool,

    /// `internal`'s. Null only once a realm's end freed the node: a teardown net.
    inline fn of(internal: *const InternalState) ?Point {
        return .{ .node = internal.reference_hold.treeNode() orelse return null, .before = internal.pointer_before_reference };
    }
};

/// DOM 6.1 "traverse", steps 1 to 3, from `from`, of an iterator with no filter: null where the iterator collection ends. Nothing
/// of a page's runs in it, so no node goes meanwhile, and the candidate is a word of this function's.
inline fn find(comptime direction: Direction, from: Point, root: *const NodeBase, what_to_show: u32) ?Point {
    var at = from;
    while (true) {
        switch (direction) {
            // "If beforeNode is false, then set node to the first node following node in iterator's iterator collection. If
            // there is no such node, then return null. If beforeNode is true, then set it to false."
            .next => {
                if (!at.before) at.node = following(at.node, root) orelse return null;
                at.before = false;
            },
            // "If beforeNode is true, then set node to the first node preceding node in iterator's iterator collection. If
            // there is no such node, then return null. If beforeNode is false, then set it to true."
            .previous => {
                if (at.before) at.node = preceding(at.node, root) orelse return null;
                at.before = true;
            },
        }
        // "Let result be the result of filtering node within iterator. If result is FILTER_ACCEPT, then break."
        if (traversal.shows(what_to_show, at.node)) return at;
    }
}

/// A step as a direct member (codegen direct_members.zig): of an iterator with no filter, so no script runs, and one that lets
/// go of a node something else holds, so none is freed. The one thing left once the iterator has moved is a wrapper for a node
/// that has none: with no memory for it the method, run again, takes another step before it throws.
inline fn direct(comptime direction: Direction, state: *State) error{AskGeneric}!?*const NodeBase {
    const internal: *InternalState = @constCast(Own.ofState(state) orelse return error.AskGeneric);
    if (internal.filter != null or internal.active_flag) return error.AskGeneric;
    const from = Point.of(internal) orelse return error.AskGeneric;
    const to = find(direction, from, internal.root_hold.treeNode() orelse return error.AskGeneric, internal.what_to_show) orelse return null;
    if (!internal.reference_hold.moveTo(to.node)) return error.AskGeneric;
    internal.pointer_before_reference = to.before;
    return to.node;
}

/// DOM §6.2 - traverse algorithm
/// Given a direction, traverse the tree and return the next accepted node
/// Spec: https://dom.spec.whatwg.org/#nodeiterator-traverse
fn traverse(instance: *runtime.Instance, comptime direction: Direction) ImplError!?*runtime.Instance {
    const internal = getInternal(instance);

    // A nested traversal must throw without overwriting the outer candidate.
    // Gecko NodeIterator::NextOrPrevNode checks the active filter first too.
    if (internal.active_flag) return error.InvalidStateError;

    const root = internal.root_hold.treeNode() orelse return null;
    if (internal.filter == null) {
        const to = find(direction, Point.of(internal) orelse return null, root, internal.what_to_show) orelse return null;
        const node = to.node.registeredInstance() orelse return null;
        setReference(instance, internal, node);
        internal.pointer_before_reference = to.before;
        return node;
    }

    // Rule 2: newer spec, one shipping browser (Firefox 157); Chrome/Safari
    // lag whatwg/dom 71372741d0's candidate-reference removal adjustment.
    // Step 1: initialize candidate from the externally visible reference.
    setCandidate(instance, internal, internal.reference_hold.get());
    internal.pointer_before_candidate = internal.pointer_before_reference;
    // Step 4, including the step 3.4 throwing path.
    defer setCandidate(instance, internal, null);

    // Steps 2-3: null at the end of the collection; otherwise find an accept.
    while (internal.candidate_hold.get()) |candidate| {
        switch (direction) {
            .next => {
                if (!internal.pointer_before_candidate) {
                    const next = following(instance_bridge.getNodeBase(candidate) orelse return null, root) orelse return null;
                    setCandidate(instance, internal, next.registeredInstance());
                }
                internal.pointer_before_candidate = false;
            },
            .previous => {
                if (internal.pointer_before_candidate) {
                    const previous = preceding(instance_bridge.getNodeBase(candidate) orelse return null, root) orelse return null;
                    setCandidate(instance, internal, previous.registeredInstance());
                }
                internal.pointer_before_candidate = true;
            },
        }
        // Step 3.3's node is the original candidate, even if removal retargets
        // the candidate tuple. Gecko holds its testNode across filtering too:
        // the filter runs script, and so may the conversion of what it
        // answers. A counted reference (refcount design 1.2: a stack frame
        // across a step that can run script), as WebKit's traversals' locals
        // are `RefPtr<Node>`s.
        const node = internal.candidate_hold.get() orelse return null;
        var held: dom_module.node_holds.RefHold = .{};
        held.set(node);
        defer held.release();
        // Step 3.4: filter. The candidate edge is cleared even when it throws.
        const result = try filterNode(instance, node);
        if (result == NodeFilter.FILTER_ACCEPT) {
            // Step 3.5: publish the adjusted tuple but return the filtered node.
            setReference(instance, internal, internal.candidate_hold.get());
            internal.pointer_before_reference = internal.pointer_before_candidate;
            return node;
        }
    }
    return null;
}

/// DOM §6 - filter algorithm
/// Filter a node within this iterator
/// Spec: https://dom.spec.whatwg.org/#concept-node-filter
fn filterNode(instance: *runtime.Instance, node: *runtime.Instance) ImplError!u16 {
    const internal = getInternal(instance);

    // Step 1: If traverser's active flag is set, throw InvalidStateError
    if (internal.active_flag) {
        return error.InvalidStateError;
    }

    // Step 2: Let n be node's nodeType attribute value − 1 - read through the
    // Node interface. A raw getState read of Node's state answered null for
    // node types whose Node state does not sit at offset 0, and those were
    // accepted without consulting whatToShow at all.
    const node_type = interfaces.Node.get_nodeType(node) catch return NodeFilter.FILTER_SKIP;
    const n: u8 = @intCast(node_type - 1);

    // Step 3: If the nth bit of whatToShow is not set, return FILTER_SKIP
    if (!NodeFilter.isNodeTypeShown(internal.what_to_show, n)) {
        return NodeFilter.FILTER_SKIP;
    }

    // Step 4: If filter is null, return FILTER_ACCEPT
    if (internal.filter == null) {
        return NodeFilter.FILTER_ACCEPT;
    }

    // Step 5: Set traverser's active flag. The traversal holds `node` across
    // the call, which runs script (`traverse`).
    internal.active_flag = true;

    // Step 6: Let result be the return value of call a user object's operation
    // with filter's callback, "acceptNode", and « node ».
    // Step 7: Unset traverser's active flag - on the throwing path too.
    // Step 8: If an exception was thrown, re-throw it (node_filter.call has).
    const result = node_filter.call(internal.filter.?, node) catch |err| {
        internal.active_flag = false;
        return err;
    };
    internal.active_flag = false;

    // Step 9: Return result
    return result;
}

// ============================================================================
// Tree traversal helpers
// ============================================================================

/// The first node that follows `node`, one of `root`'s inclusive descendants, among them in tree order: the iterator
/// collection's (DOM 6.1). Null for the last.
fn following(node: *NodeBase, root: *const NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var at = node;
    while (at != root) {
        if (at.next_sibling) |sibling| return sibling;
        at = at.parent_node orelse return null;
    }
    return null;
}

/// The first that precedes it; null for `root`, the first of them.
fn preceding(node: *NodeBase, root: *const NodeBase) ?*NodeBase {
    if (node == root) return null;
    return lastInclusiveDescendant(node.previousSibling() orelse return node.parent_node);
}

/// The last of `node`'s inclusive descendants in tree order.
fn lastInclusiveDescendant(node: *NodeBase) *NodeBase {
    var at = node;
    while (at.lastChild()) |child| at = child;
    return at;
}

// ============================================================================
// Pre-remove steps (called during node removal)
// ============================================================================

/// DOM §6.2 - NodeIterator pre-remove steps
/// Called when a node is about to be removed from the tree
/// Updates iterator state to handle the removal gracefully
/// Spec: https://dom.spec.whatwg.org/#nodeiterator-pre-removing-steps
pub fn preRemoveSteps(instance: *runtime.Instance, to_be_removed: *runtime.Instance) void {
    const internal = getInternal(instance);

    const root = internal.root_hold.get();
    // Pre-remove steps 1-2: adjust both node pointers independently.
    if (internal.reference_hold.get()) |reference| {
        const adjusted = adjustNodePointer(.{ .node = reference, .before = internal.pointer_before_reference }, root, to_be_removed);
        setReference(instance, internal, adjusted.node);
        internal.pointer_before_reference = adjusted.before;
    }
    if (internal.candidate_hold.get()) |candidate| {
        const adjusted = adjustNodePointer(.{ .node = candidate, .before = internal.pointer_before_candidate }, root, to_be_removed);
        setCandidate(instance, internal, adjusted.node);
        internal.pointer_before_candidate = adjusted.before;
    }
}

const NodePointer = struct { node: *runtime.Instance, before: bool };

/// DOM adjust a node pointer, steps 1-4.
fn adjustNodePointer(pointer: NodePointer, root: ?*runtime.Instance, removed: *runtime.Instance) NodePointer {
    // Step 1: removing any inclusive ancestor of root leaves the pointer.
    if (!isInclusiveAncestor(removed, pointer.node)) return pointer;
    if (root) |r| if (isInclusiveAncestor(removed, r)) return pointer;
    // Step 2: when before, prefer the first following node outside the subtree.
    if (pointer.before) {
        if (getNextNodeNotInSubtree(removed, root)) |next| return .{ .node = next, .before = true };
    }
    // Steps 3-4: previous sibling's last descendant, or parent, then after.
    const node = instance_bridge.getNodeBase(removed) orelse return pointer;
    const before = if (node.previousSibling()) |previous| lastInclusiveDescendant(previous) else node.parent_node orelse return pointer;
    return .{ .node = before.registeredInstance() orelse return pointer, .before = false };
}

/// Check if potential_ancestor is an inclusive ancestor of node
fn isInclusiveAncestor(potential_ancestor: *runtime.Instance, node: *runtime.Instance) bool {
    if (potential_ancestor == node) return true;

    // Use instance_bridge to get NodeBase for tree navigation
    const node_base = instance_bridge.getNodeBase(node) orelse return false;
    const ancestor_base = instance_bridge.getNodeBase(potential_ancestor) orelse return false;

    var current: ?*NodeBase = node_base.parent_node;
    while (current) |curr| {
        if (curr == ancestor_base) return true;
        current = curr.parent_node;
    }

    return false;
}

/// Get the next node after to_be_removed that is an inclusive descendant of root
/// but NOT an inclusive descendant of to_be_removed
fn getNextNodeNotInSubtree(to_be_removed: *runtime.Instance, root: ?*runtime.Instance) ?*runtime.Instance {
    // Use instance_bridge to get NodeBase for tree navigation
    const to_be_removed_base = instance_bridge.getNodeBase(to_be_removed) orelse return null;
    const root_base: ?*NodeBase = if (root) |r| instance_bridge.getNodeBase(r) else null;

    var current: ?*NodeBase = to_be_removed_base;

    // Skip the entire subtree of to_be_removed
    while (current) |node| {
        // Try next sibling
        if (node.next_sibling) |sibling| {
            // Check if sibling is within root
            if (root_base) |r| {
                if (!isInclusiveDescendantBase(sibling, r)) return null;
            }
            return instance_bridge.getInstanceTyped(runtime.Instance, sibling);
        }

        // Move up to parent
        const parent = node.parent_node orelse return null;

        // Check if parent is root - if so, no more nodes
        if (root_base) |r| {
            if (parent == r) return null;
        }

        current = parent;
    }

    return null;
}

/// Check if node is an inclusive descendant of potential_ancestor (NodeBase version)
fn isInclusiveDescendantBase(node: *NodeBase, potential_ancestor: *NodeBase) bool {
    if (node == potential_ancestor) return true;

    var current: ?*NodeBase = node.parent_node;
    while (current) |curr| {
        if (curr == potential_ancestor) return true;
        current = curr.parent_node;
    }

    return false;
}
