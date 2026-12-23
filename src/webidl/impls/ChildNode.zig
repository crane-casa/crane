//! Implementation for ChildNode mixin
//!
//! Spec: https://dom.spec.whatwg.org/#interface-childnode
//!
//! CharacterData, DocumentType and Element include ChildNode and inherit these
//! members by alias. Every includer is a Node: its tree is read through Node's
//! interface, and changed by DOM's mutation algorithms (src/dom/mutation.zig),
//! never by Node's [CEReactions] members (see "The mutation algorithms on
//! platform objects" there).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const mixins = @import("mixins");
const dom = @import("dom");
const mutation = dom.mutation;
const NodeBase = dom.NodeBase;

pub const State = interfaces.ChildNode.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    HierarchyRequestError,
    OutOfMemory,
};

const NodeOrString = mixins.ParentNode.NodeOrString;

/// Internal state for implementation-specific data
pub const InternalState = struct {};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

// =============================================================================
// ChildNode Methods
// =============================================================================

/// before(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-childnode-before
pub fn call_before(instance: *runtime.Instance, nodes: []const NodeOrString) anyerror!void {
    // Steps 1-2: "Let parent be this's parent. If parent is null, then return."
    const parent = (interfaces.Node.get_parentNode(instance) catch null) orelse return;

    // Step 3: "Let viablePreviousSibling be this's first preceding sibling not
    // in nodes; otherwise null."
    const viable_previous_sibling = firstSiblingNotIn(.preceding, try nodeOf(instance), nodes);

    // Step 4: "Let node be the result of converting nodes into a node, given
    // nodes and this's node document."
    const node = try mutation.convertNodesIntoNode(nodes, try nodeDocument(instance));
    defer mutation.dropConvertedNode(node, nodes.len);

    // Step 5: "If viablePreviousSibling is null, then set it to parent's first
    // child; otherwise to viablePreviousSibling's next sibling." Read after
    // step 4, which may have moved nodes out of this position.
    const reference = childAfter(viable_previous_sibling, try nodeOf(parent));

    // Step 6: "Pre-insert node into parent before viablePreviousSibling."
    try mutation.preInsertNode(node, parent, instanceOf(reference));
}

/// after(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-childnode-after
pub fn call_after(instance: *runtime.Instance, nodes: []const NodeOrString) anyerror!void {
    // Steps 1-2: "Let parent be this's parent. If parent is null, then return."
    const parent = (interfaces.Node.get_parentNode(instance) catch null) orelse return;

    // Step 3: "Let viableNextSibling be this's first following sibling not in
    // nodes; otherwise null."
    const viable_next_sibling = instanceOf(firstSiblingNotIn(.following, try nodeOf(instance), nodes));

    // Step 4: "Let node be the result of converting nodes into a node, given
    // nodes and this's node document."
    const node = try mutation.convertNodesIntoNode(nodes, try nodeDocument(instance));
    defer mutation.dropConvertedNode(node, nodes.len);

    // Step 5: "Pre-insert node into parent before viableNextSibling."
    try mutation.preInsertNode(node, parent, viable_next_sibling);
}

/// replaceWith(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-childnode-replacewith
pub fn call_replaceWith(instance: *runtime.Instance, nodes: []const NodeOrString) anyerror!void {
    // Steps 1-2: "Let parent be this's parent. If parent is null, then return."
    const parent = (interfaces.Node.get_parentNode(instance) catch null) orelse return;

    // Step 3: "Let viableNextSibling be this's first following sibling not in
    // nodes; otherwise null."
    const viable_next_sibling = instanceOf(firstSiblingNotIn(.following, try nodeOf(instance), nodes));

    // Step 4: "Let node be the result of converting nodes into a node, given
    // nodes and this's node document."
    const node = try mutation.convertNodesIntoNode(nodes, try nodeDocument(instance));
    defer mutation.dropConvertedNode(node, nodes.len);

    if ((interfaces.Node.get_parentNode(instance) catch null) == parent) {
        // Step 5: "If this's parent is parent, replace this with node within
        // parent." (This could have been inserted into node.)
        try mutation.replaceNode(instance, node, parent);
    } else {
        // Step 6: "Otherwise, pre-insert node into parent before
        // viableNextSibling."
        try mutation.preInsertNode(node, parent, viable_next_sibling);
    }
}

/// remove()
/// Spec: https://dom.spec.whatwg.org/#dom-childnode-remove
pub fn call_remove(instance: *runtime.Instance) anyerror!void {
    // Step 1: "If this's parent is null, then return."
    if ((interfaces.Node.get_parentNode(instance) catch null) == null) return;

    // Step 2: "Remove this."
    try mutation.removeNode(instance);
}

/// `call_remove` where nobody is told (dom.mutation removeDirectly, which asks). A direct member:
/// src/webidl/codegen/direct_members.zig.
pub fn direct_remove(node: *dom.NodeBase) error{AskGeneric}!void {
    try mutation.removeDirectly(node, node.parent_node orelse return);
}

// `before(...nodes)`, `after(...nodes)` and `replaceWith(...nodes)` where nobody is told of the change (dom.mutation asks): direct
// members, as `remove` is. What a call is given is as ParentNode's `append` has it.

pub fn direct_before(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    const parent = node.parent_node orelse return;
    try mutation.insertNodesDirectly(nodes, parent, .{ .after = firstSiblingNotIn(.preceding, node, nodes) });
}

pub fn direct_after(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    const parent = node.parent_node orelse return;
    try mutation.insertNodesDirectly(nodes, parent, .{ .child = firstSiblingNotIn(.following, node, nodes) });
}

pub fn direct_replaceWith(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    const parent = node.parent_node orelse return;
    try mutation.replaceWithNodesDirectly(node, nodes, parent, .{ .child = firstSiblingNotIn(.following, node, nodes) });
}

// =============================================================================
// Helpers
// =============================================================================

fn nodeOf(instance: *runtime.Instance) error{InvalidStateError}!*NodeBase {
    return dom.instance_bridge.getNodeBase(instance) orelse error.InvalidStateError;
}

fn instanceOf(node: ?*NodeBase) ?*runtime.Instance {
    return (node orelse return null).registeredInstance();
}

/// This's node document: every includer is a non-document node, so it is the
/// owner document.
fn nodeDocument(instance: *runtime.Instance) !*runtime.Instance {
    return (interfaces.Node.get_ownerDocument(instance) catch null) orelse error.InvalidStateError;
}

/// `node`'s first preceding or following sibling that is not in `nodes`, the member's arguments - a `[]const NodeOrString`, or
/// as a direct member has them - or null.
fn firstSiblingNotIn(comptime side: enum { preceding, following }, node: *NodeBase, nodes: anytype) ?*NodeBase {
    var at = if (side == .preceding) node.previousSibling() else node.next_sibling;
    while (at) |sibling| : (at = if (side == .preceding) sibling.previousSibling() else sibling.next_sibling) {
        if (!inNodes(nodes, sibling)) return sibling;
    }
    return null;
}

/// Whether `candidate` is one of the nodes (not strings) in `nodes`.
fn inNodes(nodes: anytype, candidate: *NodeBase) bool {
    if (@TypeOf(nodes) == *const dom.CallNodes) return std.mem.indexOfScalar(?*NodeBase, nodes.given(), candidate) != null;
    for (nodes) |item| switch (item) {
        .node => |node| if (node == candidate.registeredInstance()) return true,
        .string => {},
    };
    return false;
}

/// `parent`'s child after `sibling`, or its first for null.
fn childAfter(sibling: ?*NodeBase, parent: *NodeBase) ?*NodeBase {
    return if (sibling) |before| before.next_sibling else parent.firstChild();
}
