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
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;

pub const State = TreeWalker.State;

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
    allocator: std.mem.Allocator,

    /// The root node of the walker (never changes)
    root: ?*runtime.Instance,

    /// The current node (mutable, can be changed by navigation or setter)
    current: ?*runtime.Instance,

    /// Bitmask indicating which node types to show
    what_to_show: u32,

    /// Optional filter callback
    /// TODO: Proper WebIDL callback support - for now store as opaque pointer
    filter: ?*anyopaque,

    /// Active flag to prevent recursive invocations
    active_flag: bool,

    /// What keeps the root and the current node, for the walker and for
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

    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{
            .allocator = allocator,
            .root = null,
            .current = null,
            .what_to_show = NodeFilter.SHOW_ALL,
            .filter = null,
            .active_flag = false,
        };
    }

    pub fn deinit(self: *InternalState) void {
        // No cleanup needed - we don't own the nodes
        _ = self;
    }

    /// VTable.trace_held_nodes: what the walker's wrapper keeps - its root,
    /// its current node, and its NodeFilter callback (lane rc9, item 15).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const state = instance.stateAs(State) orelse return;
        const raw = state.own._internal orelse return;
        const internal: *const InternalState = @ptrCast(@alignCast(raw));
        internal.root_hold.trace(tracer);
        internal.current_hold.trace(tracer);
        node_filter.trace(tracer, internal.filter);
    }
};

/// Helper to access internal state from instance
/// Get internal state from instance using shared accessor (pointer cast variant)
const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) *InternalState {
    return Accessor.getCast(instance);
}

/// The edges an engine that traces no held node keeps in the holds' place
/// (`NodeMemberHold`).
const root_slot: engine.TracedSlot = .{ .name = "root" };
const current_slot: engine.TracedSlot = .{ .name = "currentNode" };

/// Set `instance`'s current node to `node`, and keep it. Script can set it to
/// any node, in any tree.
fn setCurrent(instance: *runtime.Instance, internal: *InternalState, node: *runtime.Instance) void {
    internal.current = node;
    internal.current_hold.set(instance, node, current_slot);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Document sets a new walker up through dom.traversal.
    @import("dom").traversal.installTreeWalker(&setUp);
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
    const internal = try allocator.create(InternalState);
    internal.* = InternalState.init(allocator);

    // Store internal state in instance
    const state = instance.getState(State);
    state.own._internal = internal;

    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal_ptr| {
        const internal: *InternalState = @ptrCast(@alignCast(internal_ptr));
        // One freed unwrapped lets go of the filter that waits for its
        // wrapper (node_filter.store).
        engine.forgetUnwrappedTracedOwner(instance);
        internal.root_hold.release(instance, root_slot);
        internal.current_hold.release(instance, current_slot);
        node_filter.release(internal.filter);
        internal.filter = null;
        internal.deinit();
        internal.allocator.destroy(internal);
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// `dom.traversal`'s TreeWalker set-up: createTreeWalker() steps 2-4.
fn setUp(
    instance: *runtime.Instance,
    root: *runtime.Instance,
    what_to_show: u32,
    filter: ?runtime.BorrowedCallbackInterface,
) anyerror!void {
    const internal = getInternal(instance);
    // Step 2: Set walker's root and walker's current to root.
    internal.root = root;
    internal.root_hold.set(instance, root, root_slot);
    setCurrent(instance, internal, root);
    // Step 3: Set walker's whatToShow to whatToShow.
    internal.what_to_show = what_to_show;
    // Step 4: Set walker's filter to filter.
    node_filter.release(internal.filter);
    internal.filter = null;
    internal.filter = try node_filter.store(internal.allocator, instance, filter);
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
    return state.own._internal orelse error.AskGeneric;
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

// ============================================================================
// Navigation methods
// ============================================================================

/// DOM §6.3 - TreeWalker.parentNode()
/// Move to parent node if it passes filter, return null otherwise
pub fn call_parentNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance);

    // Step 1: Let node be this's current
    var node = internal.current orelse return null;

    // Step 2: While node is non-null and is not this's root
    while (internal.root == null or node != internal.root.?) {
        // Step 2.1: Set node to node's parent
        const parent = getParentNode(node) orelse break;
        node = parent;

        // Step 2.2: If node is non-null and filtering node returns FILTER_ACCEPT
        const result = try filterNode(instance, node);
        if (result == NodeFilter.FILTER_ACCEPT) {
            setCurrent(instance, internal, node);
            return node;
        }
    }

    // Step 3: Return null
    return null;
}

/// DOM §6.3 - TreeWalker.firstChild()
/// Move to first child that passes filter
pub fn call_firstChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return try traverseChildren(instance, .first);
}

/// DOM §6.3 - TreeWalker.lastChild()
/// Move to last child that passes filter
pub fn call_lastChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return try traverseChildren(instance, .last);
}

/// DOM §6.3 - TreeWalker.previousSibling()
/// Move to previous sibling that passes filter
pub fn call_previousSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return try traverseSiblings(instance, .previous);
}

/// DOM §6.3 - TreeWalker.nextSibling()
/// Move to next sibling that passes filter
pub fn call_nextSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return try traverseSiblings(instance, .next);
}

/// DOM §6.3 - TreeWalker.previousNode()
/// Move to previous node in tree order that passes filter
pub fn call_previousNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance);

    // Step 1: Let node be this's current
    var node = internal.current orelse return null;

    // Step 2: While node is not this's root
    while (internal.root == null or node != internal.root.?) {
        // Step 2.1: Let sibling be node's previous sibling
        var sibling = getPreviousSibling(node);

        // Step 2.2: While sibling is non-null
        while (sibling) |sib| {
            // Step 2.2.1: Set node to sibling
            node = sib;

            // Step 2.2.2: Let result be the result of filtering node
            var result = try filterNode(instance, node);

            // Step 2.2.3: While result is not FILTER_REJECT and node has a child
            while (result != NodeFilter.FILTER_REJECT and hasChildren(node)) {
                // Step 2.2.3.1: Set node to node's last child
                node = getLastChild(node) orelse break;

                // Step 2.2.3.2: Set result to the result of filtering node
                result = try filterNode(instance, node);
            }

            // Step 2.2.4: If result is FILTER_ACCEPT, set current and return
            if (result == NodeFilter.FILTER_ACCEPT) {
                setCurrent(instance, internal, node);
                return node;
            }

            // Step 2.2.5: Set sibling to node's previous sibling
            sibling = getPreviousSibling(node);
        }

        // Step 2.3: If node is root or node's parent is null, return null
        if (internal.root != null and node == internal.root.?) {
            return null;
        }
        if (getParentNode(node) == null) {
            return null;
        }

        // Step 2.4: Set node to node's parent
        node = getParentNode(node).?;

        // Step 2.5: If filtering node returns FILTER_ACCEPT, set current and return
        const result = try filterNode(instance, node);
        if (result == NodeFilter.FILTER_ACCEPT) {
            setCurrent(instance, internal, node);
            return node;
        }
    }

    // Step 3: Return null
    return null;
}

/// DOM §6.3 - TreeWalker.nextNode()
/// Move to next node in tree order that passes filter
pub fn call_nextNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance);

    // Step 1: Let node be this's current
    var node = internal.current orelse return null;

    // Step 2: Let result be FILTER_ACCEPT
    var result: u16 = NodeFilter.FILTER_ACCEPT;

    // Step 3: While true
    while (true) {
        // Step 3.1: While result is not FILTER_REJECT and node has a child
        while (result != NodeFilter.FILTER_REJECT and hasChildren(node)) {
            // Step 3.1.1: Set node to its first child
            node = getFirstChild(node) orelse break;

            // Step 3.1.2: Set result to the result of filtering node
            result = try filterNode(instance, node);

            // Step 3.1.3: If result is FILTER_ACCEPT, set current and return
            if (result == NodeFilter.FILTER_ACCEPT) {
                setCurrent(instance, internal, node);
                return node;
            }
        }

        // Step 3.2: Let sibling be null
        var sibling: ?*runtime.Instance = null;

        // Step 3.3: Let temporary be node
        var temporary: ?*runtime.Instance = node;

        // Step 3.4: While temporary is non-null
        while (temporary) |temp| {
            // Step 3.4.1: If temporary is root, return null
            if (internal.root != null and temp == internal.root.?) {
                return null;
            }

            // Step 3.4.2: Set sibling to temporary's next sibling
            sibling = getNextSibling(temp);

            // Step 3.4.3: If sibling is non-null, set node and break
            if (sibling) |sib| {
                node = sib;
                break;
            }

            // Step 3.4.4: Set temporary to temporary's parent
            temporary = getParentNode(temp);
        }

        // If we didn't find a sibling, return null
        if (sibling == null) {
            return null;
        }

        // Step 3.5: Set result to the result of filtering node
        result = try filterNode(instance, node);

        // Step 3.6: If result is FILTER_ACCEPT, set current and return
        if (result == NodeFilter.FILTER_ACCEPT) {
            setCurrent(instance, internal, node);
            return node;
        }
    }
}

// ============================================================================
// Internal algorithms
// ============================================================================

/// DOM §6.3 - traverse children algorithm
fn traverseChildren(instance: *runtime.Instance, child_type: ChildType) ImplError!?*runtime.Instance {
    const internal = getInternal(instance);

    // Step 1: Let node be walker's current
    var node = internal.current orelse return null;

    // Step 2: Set node to node's first/last child
    node = switch (child_type) {
        .first => getFirstChild(node) orelse return null,
        .last => getLastChild(node) orelse return null,
    };

    // Step 3: While node is non-null
    while (true) {
        // Step 3.1: Let result be the result of filtering node
        const result = try filterNode(instance, node);

        // Step 3.2: If result is FILTER_ACCEPT, set current and return
        if (result == NodeFilter.FILTER_ACCEPT) {
            setCurrent(instance, internal, node);
            return node;
        }

        // Step 3.3: If result is FILTER_SKIP
        if (result == NodeFilter.FILTER_SKIP) {
            // Step 3.3.1: Let child be node's first/last child
            const child = switch (child_type) {
                .first => getFirstChild(node),
                .last => getLastChild(node),
            };

            // Step 3.3.2: If child is non-null, set node and continue
            if (child) |c| {
                node = c;
                continue;
            }
        }

        // Step 3.4: While node is non-null
        while (true) {
            // Step 3.4.1: Let sibling be node's next/previous sibling
            const sibling = switch (child_type) {
                .first => getNextSibling(node),
                .last => getPreviousSibling(node),
            };

            // Step 3.4.2: If sibling is non-null, set node and break
            if (sibling) |sib| {
                node = sib;
                break;
            }

            // Step 3.4.3: Let parent be node's parent
            const parent = getParentNode(node) orelse return null;

            // Step 3.4.4: If parent is null, root, or current, return null
            if (internal.root != null and parent == internal.root.?) {
                return null;
            }
            if (parent == internal.current) {
                return null;
            }

            // Step 3.4.5: Set node to parent
            node = parent;
        }
    }
}

/// DOM §6.3 - traverse siblings algorithm
fn traverseSiblings(instance: *runtime.Instance, sibling_type: SiblingType) ImplError!?*runtime.Instance {
    const internal = getInternal(instance);

    // Step 1: Let node be walker's current
    var node = internal.current orelse return null;

    // Step 2: If node is root, return null
    if (internal.root != null and node == internal.root.?) {
        return null;
    }

    // Step 3: While true
    while (true) {
        // Step 3.1: Let sibling be node's next/previous sibling
        var sibling = switch (sibling_type) {
            .next => getNextSibling(node),
            .previous => getPreviousSibling(node),
        };

        // Step 3.2: While sibling is non-null
        while (sibling) |sib| {
            // Step 3.2.1: Set node to sibling
            node = sib;

            // Step 3.2.2: Let result be the result of filtering node
            const result = try filterNode(instance, node);

            // Step 3.2.3: If result is FILTER_ACCEPT, set current and return
            if (result == NodeFilter.FILTER_ACCEPT) {
                setCurrent(instance, internal, node);
                return node;
            }

            // Step 3.2.4: Set sibling to node's first/last child
            sibling = switch (sibling_type) {
                .next => getFirstChild(node),
                .previous => getLastChild(node),
            };

            // Step 3.2.5: If result is FILTER_REJECT or sibling is null
            if (result == NodeFilter.FILTER_REJECT or sibling == null) {
                // Set sibling to node's next/previous sibling
                sibling = switch (sibling_type) {
                    .next => getNextSibling(node),
                    .previous => getPreviousSibling(node),
                };
            }
        }

        // Step 3.3: Set node to node's parent
        const parent = getParentNode(node);
        node = parent orelse return null;

        // Step 3.4: If node is null or root, return null
        if (internal.root != null and node == internal.root.?) {
            return null;
        }

        // Step 3.5: If filtering node returns FILTER_ACCEPT, return null
        const result = try filterNode(instance, node);
        if (result == NodeFilter.FILTER_ACCEPT) {
            return null;
        }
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
    const node_type = getNodeType(node);
    const n: u8 = @intCast(node_type - 1);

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

// ============================================================================
// Tree traversal helpers (through Node's generated interface)
// ============================================================================

fn getParentNode(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_parentNode(node) catch null;
}

fn getFirstChild(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_firstChild(node) catch null;
}

fn getLastChild(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_lastChild(node) catch null;
}

fn getNextSibling(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_nextSibling(node) catch null;
}

fn getPreviousSibling(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_previousSibling(node) catch null;
}

fn hasChildren(node: *runtime.Instance) bool {
    return interfaces.Node.call_hasChildNodes(node) catch false;
}

/// Get the node type from a node instance
fn getNodeType(node: *runtime.Instance) u16 {
    return interfaces.Node.get_nodeType(node) catch 1; // Default to ELEMENT_NODE
}
