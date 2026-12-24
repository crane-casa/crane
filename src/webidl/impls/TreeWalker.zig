//! Implementation for TreeWalker interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-treewalker
//! WHATWG DOM Standard §6.3
//!
//! TreeWalker objects can be used to filter and traverse node trees.
//! Unlike NodeIterator, TreeWalker provides rich navigation methods
//! (parentNode, firstChild, lastChild, previousSibling, nextSibling)
//! and maintains a mutable currentNode pointer.
//!
//! Migrated from: webidl/src/dom/TreeWalker.zig

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const TreeWalker = interfaces.TreeWalker;

/// DOM §6.3 NodeFilter's constants, from its generated interface.
const NodeFilter = struct {
    const FILTER_ACCEPT = interfaces.NodeFilter.get_FILTER_ACCEPT();
    const FILTER_REJECT = interfaces.NodeFilter.get_FILTER_REJECT();
    const FILTER_SKIP = interfaces.NodeFilter.get_FILTER_SKIP();
    const SHOW_ALL = interfaces.NodeFilter.get_SHOW_ALL();
};
const node_filter = @import("node_filter");
const dom_module = @import("dom");
const NodeMemberHold = dom_module.node_holds.NodeMemberHold;
const NodeBase = dom_module.NodeBase;

pub const State = TreeWalker.State;
const Own = runtime.OwnState(State, InternalState);

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
    /// The filter threw, and its exception has been rethrown (filter step 8).
    ExceptionPending,
};

/// Child traversal type
pub const ChildType = enum { first, last };

/// Sibling traversal type
pub const SiblingType = enum { next, previous };

/// Internal state for TreeWalker
/// Spec: https://dom.spec.whatwg.org/#concept-treewalker-state
pub const InternalState = struct {
    /// In the walker's own State (runtime.OwnState): a page that reads its text makes a walker for each piece of it, and a block of its
    /// own for this was one more to make and to free with each.
    pub const embedded_in_state = true;

    /// Bitmask indicating which node types to show
    what_to_show: u32 = NodeFilter.SHOW_ALL,

    /// Active flag to prevent recursive invocations
    active_flag: bool = false,

    /// Optional filter callback
    /// TODO: Proper WebIDL callback support - for now store as opaque pointer
    filter: ?*anyopaque = null,

    /// The walker's root, which never changes, and its current node, which
    /// each step and script move; and what keeps them, for the walker and for
    /// script (GitHub #785): one counted reference on each, named to the
    /// collector (`traceHeldNodes`), so a walker script holds keeps them, and
    /// through them their trees and documents. A step is two counts; nothing
    /// is written on the walker's wrapper, and no wrapper is made for a node.
    /// WebKit: NodeIteratorBase's `const Ref<Node> m_root` (Source/WebCore/
    /// dom/Traversal.h), TreeWalker's `Ref<Node> m_current` (dom/TreeWalker.h)
    /// and JSTreeWalker::visitAdditionalChildrenInGCThread; Blink traces
    /// `Member<Node>`s (NodeIteratorBase::Trace, TreeWalker::Trace). They were
    /// bare pointers once (lane ownerdoc, crane/od-tree-walker-keeps-its-
    /// nodes.html), then an edge from the walker's wrapper each.
    root_hold: NodeMemberHold = .{},
    current_hold: NodeMemberHold = .{},

    /// runtime.VTable.ends_plainly: it has no filter: `deinit` would find these
    /// two holds and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "what_to_show", "active_flag", "filter", "root_hold", "current_hold" });
        }
        const self: *const InternalState = &state._embedded;
        return self.filter == null and NodeMemberHold.may_end_plainly;
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void {
        const self: *InternalState = &state._embedded;
        self.root_hold.letBothGo(&self.current_hold, queue);
    }

    /// VTable.trace_held_nodes: what the walker's wrapper keeps - its root,
    /// its current node, and its NodeFilter callback (lane rc9, item 15).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = Own.get(instance) orelse return;
        internal.root_hold.trace(tracer);
        internal.current_hold.trace(tracer);
        node_filter.trace(tracer, internal.filter);
    }
};

fn getInternal(instance: *runtime.Instance) *InternalState {
    return Own.get(instance) orelse invariant.fail(@src(), "a TreeWalker without its state");
}

/// The edges an engine that traces no held node keeps in the holds' place
/// (`NodeMemberHold`).
const root_slot: engine.TracedSlot = .{ .name = "root" };
const current_slot: engine.TracedSlot = .{ .name = "currentNode" };

/// Set `instance`'s current node to `node`, and keep it. Script can set it to
/// any node, in any tree.
fn setCurrent(instance: *runtime.Instance, internal: *InternalState, node: *runtime.Instance) void {
    internal.current_hold.set(instance, node, current_slot);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Document sets a new walker up through dom.traversal.
    @import("dom").traversal.installTreeWalker(&setUp);
}

/// What a walker may be given at construction (`initWith`): the root and whatToShow of a createTreeWalker() with no filter
/// (dom.traversal.Walk).
pub const construction_args = .{"walk"};

/// The walker's own construction steps, and with `walk` steps 2 and 3 of createTreeWalker() in the same writes. A page makes a walker for
/// each piece of text that it reads: a second call, which found the walker's state again, was 60 instructions of the 1,670 that one takes
/// with its end.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = Own.createFor(StateType, instance);
    if (comptime @hasField(@TypeOf(args), "walk")) {
        // Step 3: "Set walker's whatToShow to whatToShow."
        internal.* = .{ .what_to_show = args.walk.what_to_show };
        // Step 2: "Set walker's root and walker's current to root."
        internal.root_hold.takeBoth(&internal.current_hold, instance, args.walk.root, root_slot, current_slot);
    } else internal.* = .{};
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    // One freed unwrapped lets go of the filter that waits for its
    // wrapper (node_filter.store).
    engine.forgetUnwrappedTracedOwner(instance);
    internal.root_hold.release(instance, root_slot);
    internal.current_hold.release(instance, current_slot);
    node_filter.release(internal.filter);
    internal.filter = null;
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// `dom.traversal`'s TreeWalker set-up: createTreeWalker() steps 2-4.
fn setUp(
    instance: *runtime.Instance,
    root: *NodeBase,
    what_to_show: u32,
    filter: ?runtime.BorrowedCallbackInterface,
) anyerror!void {
    const internal = getInternal(instance);
    // Step 2: "Set walker's root and walker's current to root."
    internal.root_hold.takeBoth(&internal.current_hold, instance, root, root_slot, current_slot);
    // Step 3: "Set walker's whatToShow to whatToShow."
    internal.what_to_show = what_to_show;
    // Step 4: "Set walker's filter to filter."
    if (filter != null) internal.filter = try node_filter.store(runtime.allocatorOf(instance), instance, filter);
}

// ============================================================================
// Getters
// ============================================================================

/// DOM §6.3 - TreeWalker.root
/// Returns the root node: the one the walker holds, so the same object at
/// every read ([SameObject]).
pub fn get_root(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // Null only once a realm's end freed the node: a teardown net.
    return getInternal(instance).root_hold.get() orelse error.InvalidStateError;
}

/// DOM §6.3 - TreeWalker.whatToShow
/// Returns the whatToShow bitmask
pub fn get_whatToShow(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance);
    return internal.what_to_show;
}

/// DOM §6.3 - TreeWalker.filter
/// The filter: the object createTreeWalker() was given, or null for none.
pub fn get_filter(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    const internal = getInternal(instance);
    return node_filter.fromStored(instance.ctx, internal.filter);
}

/// DOM §6.3 - TreeWalker.currentNode getter
/// Returns the current node
pub fn get_currentNode(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // Null only once a realm's end freed the node: a teardown net.
    return getInternal(instance).current_hold.get() orelse error.InvalidStateError;
}

// The two nodes, as direct members (codegen direct_members.zig): of the walker's State alone.

fn directState(state: *const State) error{AskGeneric}!*const InternalState {
    return Own.ofState(state) orelse error.AskGeneric;
}

pub fn direct_root(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    return (try directState(state)).root_hold.get() orelse error.AskGeneric;
}

pub fn direct_currentNode(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    return (try directState(state)).current_hold.get() orelse error.AskGeneric;
}

/// DOM §6.3 - TreeWalker.currentNode setter
/// Sets the current node to the given value
pub fn set_currentNode(instance: *runtime.Instance, value: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);
    setCurrent(instance, internal, value);
}

/// The same as a direct member (codegen direct_members.zig), of a walker that lets go of a node something else holds, so none
/// is freed.
pub fn direct_set_currentNode(state: *State, node: *NodeBase) error{AskGeneric}!void {
    const internal: *InternalState = @constCast(try directState(state));
    if (!internal.current_hold.moveTo(node)) return error.AskGeneric;
}

// ============================================================================
// Navigation methods
// ============================================================================

/// What filtering a node says of it: `NodeFilter`'s FILTER_ACCEPT, FILTER_REJECT or FILTER_SKIP, and any other number a
/// filter returns.
const Verdict = u16;

/// DOM 6, "filter a node within a traverser", of a walker with no filter: the node's kind is one it shows, or not (steps 2
/// to 4). Nothing of a page's runs, so nothing changes under the step that asks.
const Shown = struct {
    what_to_show: u32,

    const Error = error{};

    inline fn of(self: Shown, node: *NodeBase) Error!Verdict {
        return if (dom_module.traversal.shows(self.what_to_show, node)) NodeFilter.FILTER_ACCEPT else NodeFilter.FILTER_SKIP;
    }
};

/// The same, of a walker with a filter (`filterNode`), which runs script.
const Asked = struct {
    instance: *runtime.Instance,

    const Error = ImplError;

    fn of(self: Asked, node: *NodeBase) Error!Verdict {
        return filterNode(self.instance, node.registeredInstance() orelse return error.InvalidStateError);
    }
};

/// The nodes a step goes between: the tree's own.
const Nodes = struct {
    root: *NodeBase,
    current: *NodeBase,

    /// Null only once a realm's end freed one of them: a teardown net.
    inline fn of(internal: *const InternalState) ?Nodes {
        return .{ .root = internal.root_hold.treeNode() orelse return null, .current = internal.current_hold.treeNode() orelse return null };
    }
};

const Step = enum { parentNode, firstChild, lastChild, previousSibling, nextSibling, previousNode, nextNode };

/// The node a step goes to, or null for one that stays: the methods' algorithms (DOM 6.3), of a walker whose nodes
/// `filter` judges.
inline fn find(comptime step: Step, nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    return switch (step) {
        .parentNode => parentFrom(nodes, filter),
        .firstChild => childFrom(.first, nodes, filter),
        .lastChild => childFrom(.last, nodes, filter),
        .previousSibling => siblingFrom(.previous, nodes, filter),
        .nextSibling => siblingFrom(.next, nodes, filter),
        .previousNode => previousFrom(nodes, filter),
        .nextNode => nextFrom(nodes, filter),
    };
}

/// A method: its step, and the walker's current node.
fn call(comptime step: Step, instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance);
    const nodes = Nodes.of(internal) orelse return null;
    const found = if (internal.filter == null and !internal.active_flag)
        try find(step, nodes, Shown{ .what_to_show = internal.what_to_show })
    else
        try find(step, nodes, Asked{ .instance = instance });
    const node = (found orelse return null).registeredInstance() orelse return null;
    setCurrent(instance, internal, node);
    return node;
}

/// The same as a direct member (codegen direct_members.zig): of a walker with no filter, so no script runs, and one that lets
/// go of a node something else holds, so none is freed. The one thing left once the walker has moved is a wrapper for a node
/// that has none: with no memory for it the method, run again, takes another step before it throws.
inline fn direct(comptime step: Step, state: *State) error{AskGeneric}!?*const NodeBase {
    const internal: *InternalState = @constCast(Own.ofState(state) orelse return error.AskGeneric);
    if (internal.filter != null or internal.active_flag) return error.AskGeneric;
    const nodes = Nodes.of(internal) orelse return error.AskGeneric;
    const node = (try find(step, nodes, Shown{ .what_to_show = internal.what_to_show })) orelse return null;
    if (!internal.current_hold.moveTo(node)) return error.AskGeneric;
    return node;
}

/// DOM §6.3 - TreeWalker.parentNode()
/// Move to parent node if it passes filter, return null otherwise
pub fn call_parentNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.parentNode, instance);
}

pub fn direct_parentNode(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.parentNode, state);
}

/// DOM §6.3 - TreeWalker.firstChild()
/// Move to first child that passes filter
pub fn call_firstChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.firstChild, instance);
}

pub fn direct_firstChild(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.firstChild, state);
}

/// DOM §6.3 - TreeWalker.lastChild()
/// Move to last child that passes filter
pub fn call_lastChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.lastChild, instance);
}

pub fn direct_lastChild(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.lastChild, state);
}

/// DOM §6.3 - TreeWalker.previousSibling()
/// Move to previous sibling that passes filter
pub fn call_previousSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.previousSibling, instance);
}

pub fn direct_previousSibling(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.previousSibling, state);
}

/// DOM §6.3 - TreeWalker.nextSibling()
/// Move to next sibling that passes filter
pub fn call_nextSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.nextSibling, instance);
}

pub fn direct_nextSibling(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.nextSibling, state);
}

/// DOM §6.3 - TreeWalker.previousNode()
/// Move to previous node in tree order that passes filter
pub fn call_previousNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.previousNode, instance);
}

pub fn direct_previousNode(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.previousNode, state);
}

/// DOM §6.3 - TreeWalker.nextNode()
/// Move to next node in tree order that passes filter
pub fn call_nextNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return call(.nextNode, instance);
}

pub fn direct_nextNode(state: *State) error{AskGeneric}!?*const NodeBase {
    return direct(.nextNode, state);
}

// ============================================================================
// Internal algorithms
// ============================================================================

/// The parentNode() method steps.
fn parentFrom(nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    // 1. "Let node be this's current."
    var node = nodes.current;
    // 2. "While node is non-null and is not this's root:"
    while (node != nodes.root) {
        // 1. "Set node to node's parent."
        node = node.parent_node orelse break;
        // 2. "If node is non-null and filtering node within this returns FILTER_ACCEPT, then set this's current to node
        // and return node."
        if (try filter.of(node) == NodeFilter.FILTER_ACCEPT) return node;
    }
    // 3. "Return null."
    return null;
}

/// The previousNode() method steps.
fn previousFrom(nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    // 1. "Let node be this's current."
    var node = nodes.current;
    // 2. "While node is not this's root:"
    while (node != nodes.root) {
        // 1. "Let sibling be node's previous sibling."
        var sibling = node.previousSibling();
        // 2. "While sibling is non-null:"
        while (sibling) |at| {
            // 1. "Set node to sibling."
            node = at;
            // 2. "Let result be the result of filtering node within this."
            var result = try filter.of(node);
            // 3. "While result is not FILTER_REJECT and node has a child:"
            while (result != NodeFilter.FILTER_REJECT) {
                // 1. "Set node to node's last child." 2. "Set result to the result of filtering node within this."
                node = node.lastChild() orelse break;
                result = try filter.of(node);
            }
            // 4. "If result is FILTER_ACCEPT, then set this's current to node and return node."
            if (result == NodeFilter.FILTER_ACCEPT) return node;
            // 5. "Set sibling to node's previous sibling."
            sibling = node.previousSibling();
        }
        // 3. "If node is this's root or node's parent is null, then return null."
        if (node == nodes.root) return null;
        // 4. "Set node to node's parent."
        node = node.parent_node orelse return null;
        // 5. "If the return value of filtering node within this is FILTER_ACCEPT, then set this's current to node and
        // return node."
        if (try filter.of(node) == NodeFilter.FILTER_ACCEPT) return node;
    }
    // 3. "Return null."
    return null;
}

/// The nextNode() method steps.
fn nextFrom(nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    // 1. "Let node be this's current." 2. "Let result be FILTER_ACCEPT."
    var node = nodes.current;
    var result: Verdict = NodeFilter.FILTER_ACCEPT;
    // 3. "While true:"
    while (true) {
        // 1. "While result is not FILTER_REJECT and node has a child:"
        while (result != NodeFilter.FILTER_REJECT) {
            // 1. "Set node to its first child." 2. "Set result to the result of filtering node within this."
            node = node.firstChild() orelse break;
            result = try filter.of(node);
            // 3. "If result is FILTER_ACCEPT, then set this's current to node and return node."
            if (result == NodeFilter.FILTER_ACCEPT) return node;
        }
        // 2. "Let sibling be null." 3. "Let temporary be node." 4. "While temporary is non-null:"
        var temporary = node;
        node = while (true) {
            // 1. "If temporary is this's root, then return null."
            if (temporary == nodes.root) return null;
            // 2. "Set sibling to temporary's next sibling." 3. "If sibling is non-null, then set node to sibling and break."
            if (temporary.next_sibling) |sibling| break sibling;
            // 4. "Set temporary to temporary's parent."
            temporary = temporary.parent_node orelse return null;
        };
        // 5. "Set result to the result of filtering node within this."
        result = try filter.of(node);
        // 6. "If result is FILTER_ACCEPT, then set this's current to node and return node."
        if (result == NodeFilter.FILTER_ACCEPT) return node;
    }
}

/// "Traverse children" (DOM 6.3), given a walker and a type.
fn childFrom(comptime child_type: ChildType, nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    // 1. "Let node be walker's current." 2. "Set node to node's first child if type is first, and node's last child if type
    // is last."
    var node = childOf(child_type, nodes.current) orelse return null;
    // 3. "While node is non-null:"
    while (true) {
        // 1. "Let result be the result of filtering node within walker."
        const result = try filter.of(node);
        // 2. "If result is FILTER_ACCEPT, then set walker's current to node and return node."
        if (result == NodeFilter.FILTER_ACCEPT) return node;
        // 3. "If result is FILTER_SKIP: let child be node's first child if type is first, and node's last child if type is
        // last. If child is non-null, then set node to child and continue."
        if (result == NodeFilter.FILTER_SKIP) if (childOf(child_type, node)) |child| {
            node = child;
            continue;
        };
        // 4. "While node is non-null:"
        node = while (true) {
            // 1. "Let sibling be node's next sibling if type is first, and node's previous sibling if type is last." 2. "If
            // sibling is non-null, then set node to sibling and break."
            const sibling = switch (child_type) {
                .first => node.next_sibling,
                .last => node.previousSibling(),
            };
            if (sibling) |found| break found;
            // 3. "Let parent be node's parent." 4. "If parent is null, walker's root, or walker's current, then return null."
            const parent = node.parent_node orelse return null;
            if (parent == nodes.root or parent == nodes.current) return null;
            // 5. "Set node to parent."
            node = parent;
        };
    }
    // 4. "Return null": step 3.4.4 has.
}

inline fn childOf(comptime child_type: ChildType, node: *NodeBase) ?*NodeBase {
    return switch (child_type) {
        .first => node.firstChild(),
        .last => node.lastChild(),
    };
}

inline fn siblingOf(comptime sibling_type: SiblingType, node: *NodeBase) ?*NodeBase {
    return switch (sibling_type) {
        .next => node.next_sibling,
        .previous => node.previousSibling(),
    };
}

/// "Traverse siblings" (DOM 6.3), given a walker and a type.
fn siblingFrom(comptime sibling_type: SiblingType, nodes: Nodes, filter: anytype) @TypeOf(filter).Error!?*NodeBase {
    // 1. "Let node be walker's current." 2. "If node is root, then return null."
    var node = nodes.current;
    if (node == nodes.root) return null;
    // 3. "While true:"
    while (true) {
        // 1. "Let sibling be node's next sibling if type is next, and node's previous sibling if type is previous."
        var sibling = siblingOf(sibling_type, node);
        // 2. "While sibling is non-null:"
        while (sibling) |at| {
            // 1. "Set node to sibling." 2. "Let result be the result of filtering node within walker."
            node = at;
            const result = try filter.of(node);
            // 3. "If result is FILTER_ACCEPT, then set walker's current to node and return node."
            if (result == NodeFilter.FILTER_ACCEPT) return node;
            // 4. "Set sibling to node's first child if type is next, and node's last child if type is previous."
            sibling = switch (sibling_type) {
                .next => node.firstChild(),
                .previous => node.lastChild(),
            };
            // 5. "If result is FILTER_REJECT or sibling is null, then set sibling to node's next sibling if type is next,
            // and node's previous sibling if type is previous."
            if (result == NodeFilter.FILTER_REJECT or sibling == null) sibling = siblingOf(sibling_type, node);
        }
        // 3. "Set node to node's parent." 4. "If node is null or walker's root, then return null."
        node = node.parent_node orelse return null;
        if (node == nodes.root) return null;
        // 5. "If the return value of filtering node within walker is FILTER_ACCEPT, then return null."
        if (try filter.of(node) == NodeFilter.FILTER_ACCEPT) return null;
    }
}

/// DOM §6 - filter algorithm
/// Filter a node within this walker
fn filterNode(instance: *runtime.Instance, node: *runtime.Instance) ImplError!u16 {
    const internal = getInternal(instance);

    // Step 1: If traverser's active flag is set, throw InvalidStateError
    if (internal.active_flag) {
        return error.InvalidStateError;
    }

    // Step 2: Let n be node's nodeType attribute value − 1
    const n: u8 = @intCast((interfaces.Node.get_nodeType(node) catch 1) - 1);

    // Step 3: If the nth bit (where 0 is the least significant bit) of
    // whatToShow is not set, return FILTER_SKIP
    if ((internal.what_to_show & (@as(u32, 1) << @intCast(n))) == 0) {
        return NodeFilter.FILTER_SKIP;
    }

    // Step 4: If filter is null, return FILTER_ACCEPT
    if (internal.filter == null) {
        return NodeFilter.FILTER_ACCEPT;
    }

    // Step 5: Set traverser's active flag
    internal.active_flag = true;

    // The traversal holds `node` across the call, which runs script (refcount
    // design 1.2: a stack frame across a step that can run script; WebKit's
    // traversals keep `RefPtr<Node>` locals). SHADOW MODE: counted only.
    var held: dom_module.node_holds.RefHold = .{};
    held.set(node);
    defer held.release();

    // Step 6: Let result be the return value of call a user object's operation
    // with filter's callback, "acceptNode", and « node ».
    // Step 7: Unset traverser's active flag - on the throwing path too.
    // Step 8: If an exception was thrown, re-throw it (node_filter.call has).
    const result = node_filter.call(internal.filter.?, node) catch |err| {
        internal.active_flag = false;
        return err;
    };
    internal.active_flag = false;

    // Step 8: Return result
    return result;
}
