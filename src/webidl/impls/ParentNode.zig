//! Implementation for ParentNode mixin
//!
//! Spec: https://dom.spec.whatwg.org/#interface-parentnode
//!
//! This impl contains the actual logic for ParentNode methods. The mixin file
//! delegates to these functions.
//!
//! The ParentNode mixin defines:
//! - children (HTMLCollection of child elements)
//! - firstElementChild
//! - lastElementChild
//! - childElementCount
//! - prepend(nodes...)
//! - append(nodes...)
//! - replaceChildren(nodes...)
//! - querySelector(selectors)
//! - querySelectorAll(selectors)

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");

const live_collections = @import("dom").live_collections;
const dom = @import("dom");
const NodeBase = dom.NodeBase;

// Node-tree reads go through Node's generated interface (AGENTS.md "The impls
// boundary"). Each getter forwards verbatim to Node's own (no brand check, no
// conversion, no reaction scope: interfaces/Node.zig), so these cost what the
// impl helpers they replace did; a node with no Node state reads as null.
fn firstChild(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_firstChild(node) catch null;
}
fn nextSibling(node: *runtime.Instance) ?*runtime.Instance {
    return interfaces.Node.get_nextSibling(node) catch null;
}
fn nodeType(node: *runtime.Instance) ?u16 {
    return interfaces.Node.get_nodeType(node) catch null;
}

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    SyntaxError,
    OutOfMemory,
    HierarchyRequestError,
    NotFoundError,
};

/// Union type for nodes or strings (used in variadic node methods)
/// Spec: https://dom.spec.whatwg.org/#converting-nodes-into-a-node
pub const NodeOrString = union(enum) {
    node: *runtime.Instance,
    string: []const u8,

    /// What each field's member type is, for the binding's union conversion
    /// (WebIDL 3.2.25; webidl.union_arms). `(Node or DOMString)` intentionally
    /// remains `mixins.ParentNode.NodeOrString` (via
    /// `argument_unions.writtenAsAnotherType`, pinned by
    /// `tests/codegen/mixin_inheritance_test.zig`).
    pub const arms = [_]webidl.UnionArm{
        .{ .field = "node", .kind = .{ .interface = "Node" } },
        .{ .field = "string", .kind = .string },
    };
};

/// Internal state for ParentNode mixin
/// Per DOM spec, ParentNode mixin doesn't define any internal slots.
/// It operates on the node's existing children (from Node interface).
/// This struct exists for compatibility with the interface State pattern.
pub const InternalState = struct {};

// =============================================================================
// ParentNode Attribute Getters
// =============================================================================

/// Get the first child that is an element
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-firstelementchild
pub fn get_firstElementChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return instanceOf(direct_firstElementChild(nodeOf(instance) orelse return null));
}

/// Get the last child that is an element
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-lastelementchild
pub fn get_lastElementChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return instanceOf(direct_lastElementChild(nodeOf(instance) orelse return null));
}

/// Get the number of child elements
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-childelementcount
pub fn get_childElementCount(instance: *runtime.Instance) anyerror!u32 {
    return direct_childElementCount(nodeOf(instance) orelse return 0);
}

// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621): functions of the node alone, which the binding answers script with.

fn nodeOf(instance: *runtime.Instance) ?*const NodeBase {
    return dom.instance_bridge.getNodeBase(instance);
}

fn instanceOf(node: ?*const NodeBase) ?*runtime.Instance {
    return (node orelse return null).registeredInstance();
}

pub fn direct_firstElementChild(node: *const NodeBase) ?*const NodeBase {
    return node.firstElementChild();
}

pub fn direct_lastElementChild(node: *const NodeBase) ?*const NodeBase {
    return node.lastElementChild();
}

pub fn direct_childElementCount(node: *const NodeBase) u32 {
    // The parent keeps the number of a long list's (dom.child_index).
    return dom.child_index.elements.lengthHere(@constCast(node));
}

/// A selector that does not parse is the generic callback's, which throws the SyntaxError.
pub fn direct_querySelector(node: *const NodeBase, selectors: *dom.CallText) error{AskGeneric}!?*const NodeBase {
    const found = dom.selector_matching.querySelectorText(node, selectors);
    if (found == .ask) return error.AskGeneric;
    return found.node();
}

/// `querySelectorAll(selectors)`. A selector that does not parse is the generic callback's, which throws the SyntaxError.
///
/// This function declares the room for the first finds and nothing else, unfilled: ReleaseSafe's 0xAA fill would write 256 bytes for
/// every search (the user's approval, 2026-11-06 18:04 UTC: "ok to turn off ReleaseSafe's safety around the buffer"). `searchIn`,
/// which uses it, keeps every check, and reads the part that the search has written.
pub fn direct_querySelectorAll(node: *const NodeBase, selectors: *dom.CallText) error{AskGeneric}!*runtime.Instance {
    @setRuntimeSafety(false);
    var first_finds: FirstFinds = undefined;
    return searchIn(&first_finds, node, selectors) catch error.AskGeneric;
}

/// Twice the room that an array of finds has when it is first made: most searches make none of the heap's.
const FirstFinds = [32]*NodeBase;

fn searchIn(first_finds: *FirstFinds, node: *const NodeBase, selectors: *dom.CallText) !*runtime.Instance {
    const searched = node.instance();
    var room: std.heap.BufferFirstAllocator = .init(std.mem.sliceAsBytes(first_finds), runtime.allocatorOf(searched));
    // The finds have all of the buffer from the first on, as an array that `room` gave would: asking for it, and giving it back, was
    // more than the search of a small part of a page.
    room.fixed_buffer_allocator.end_index = @sizeOf(FirstFinds);
    var found: std.ArrayList(*NodeBase) = .initBuffer(first_finds);
    first_finds[0..no_finds.len].* = no_finds;
    found.items.len = no_finds.len;
    defer if (!inFirst(first_finds, &found)) found.deinit(room.allocator());
    const every = dom.selector_matching.querySelectorAllText(node, selectors, room.allocator(), &found);
    if (every == .ask) return error.AskGeneric;
    const list = try interfaces.NodeList.init(runtime.allocatorOf(searched), searched.ctx);
    errdefer runtime.Instance.deinit(list);
    if (every.again()) |answer| {
        try dom.node_lists.setAgain(list, @constCast(node), answer);
        return list;
    }
    try dom.node_lists.setFound(list, @constCast(node), &found, inFirst(first_finds, &found));
    if (every.worth()) |entry| if (dom.node_lists.lend(list)) |answer| dom.selector_matching.rememberEvery(node, entry, &answer);
    return list;
}

/// What an array of finds begins with (dom.node_holds.ListNodes.take).
const no_finds = dom.node_holds.ListNodes.no_finds;

/// Whether the finds are in the call's own buffer still.
inline fn inFirst(first_finds: *const FirstFinds, found: *const std.ArrayList(*NodeBase)) bool {
    return found.items.ptr == @as([*]const *NodeBase, first_finds);
}

// ... and writers of the tree (lane ins653, GitHub #653, #856): what a call is given - nodes, strings that become Texts, eight at
// most - comes where nobody is told of the change (dom.mutation asks).

/// `append(...nodes)`.
pub fn direct_append(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    try dom.mutation.insertNodesDirectly(nodes, node, .end);
}

/// `prepend(...nodes)`.
pub fn direct_prepend(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    try dom.mutation.insertNodesDirectly(nodes, node, .start);
}

/// `replaceChildren(...nodes)`.
pub fn direct_replaceChildren(node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void {
    try dom.mutation.replaceAllWithNodesDirectly(nodes, node);
}

/// Create an HTMLCollection of child elements
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-children
pub fn get_children(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const allocator = instance.ctx.getAllocator();

    const collection = interfaces.HTMLCollection.init(
        allocator,
        instance.ctx,
    ) catch return error.OutOfMemory;
    errdefer runtime.gc.releaseOwned(collection);

    // DOM: "an HTMLCollection collection rooted at this matching only element
    // children" - live, so it answers for the tree as it is when read. The
    // filter is HTMLCollection's, reached through dom.live_collections.
    try live_collections.elementChildren(collection, instance);
    return collection;
}

// =============================================================================
// Selector Matching (querySelector, querySelectorAll)
// =============================================================================

/// querySelector(selectors): DOM "scope-match a selectors string" against
/// this, the first result or null. The matching is dom.selector_matching's,
/// shared with Element's matches() and closest().
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-queryselector
pub fn call_querySelector(instance: *runtime.Instance, selectors: runtime.DOMString) anyerror!?*runtime.Instance {
    return dom.selector_matching.querySelector(instance, selectors.asSlice());
}

/// querySelectorAll(selectors): the static result of "scope-match a
/// selectors string" against this.
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-queryselectorall
pub fn call_querySelectorAll(instance: *runtime.Instance, selectors: runtime.DOMString) anyerror!*runtime.Instance {
    const allocator = runtime.allocatorOf(instance);
    // The matching elements, in tree order - collected first, then made the
    // static list's in one step, which takes the array.
    var found: std.ArrayList(*NodeBase) = .empty;
    defer found.deinit(allocator);
    const node = dom.instance_bridge.getNodeBase(@ptrCast(instance)) orelse return error.InvalidStateError;
    try found.appendSlice(allocator, &no_finds);
    try dom.selector_matching.querySelectorAll(allocator, instance, selectors.asSlice(), &found);
    const list = try interfaces.NodeList.init(allocator, instance.ctx);
    errdefer runtime.Instance.deinit(list);
    try dom.node_lists.setFound(list, node, &found, false);
    return list;
}

// =============================================================================
// ParentNode Mutation Methods
// =============================================================================

/// prepend(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-prepend
pub fn call_prepend(instance: *runtime.Instance, nodes: []const mixins.ParentNode.NodeOrString) anyerror!void {
    // Step 1: "Let node be the result of converting nodes into a node given
    // nodes and this's node document."
    const node = try dom.mutation.convertNodesIntoNode(nodes, nodeDocument(instance));
    defer dom.mutation.dropConvertedNode(node, nodes.len);

    // Step 2: "Pre-insert node into this before this's first child."
    try dom.mutation.preInsertNode(node, instance, firstChild(instance));
}

/// append(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-append
pub fn call_append(instance: *runtime.Instance, nodes: []const mixins.ParentNode.NodeOrString) anyerror!void {
    // Step 1: "Let node be the result of converting nodes into a node given
    // nodes and this's node document."
    const node = try dom.mutation.convertNodesIntoNode(nodes, nodeDocument(instance));
    defer dom.mutation.dropConvertedNode(node, nodes.len);

    // Step 2: "Append node to this."
    try dom.mutation.appendNode(node, instance);
}

/// replaceChildren(...nodes)
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-replacechildren
pub fn call_replaceChildren(instance: *runtime.Instance, nodes: []const mixins.ParentNode.NodeOrString) anyerror!void {
    // Step 1: "Let node be the result of converting nodes into a node given
    // nodes and this's node document."
    const node = try dom.mutation.convertNodesIntoNode(nodes, nodeDocument(instance));
    defer dom.mutation.dropConvertedNode(node, nodes.len);

    // Step 2: ensure pre-insert validity, excluding this's current children.
    const parent_base = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
    const node_base = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
    try dom.mutation.ensureReplaceChildrenValidity(node_base, parent_base);
    // Step 3: replace all with node within this.
    try dom.mutation.replaceAll(@as(?*NodeBase, node_base), parent_base);
}

/// moveBefore(node, child) - DOM ParentNode: move node into this before
/// child, keeping its state (DOM "move", src/dom/mutation.zig).
/// Spec: https://dom.spec.whatwg.org/#dom-parentnode-movebefore
///
/// The generated function's [CEReactions] scope is the one the move's
/// connectedMoveCallback (or disconnected + connected) reactions run in;
/// mutation.moveNode opens none of its own.
pub fn call_moveBefore(instance: *runtime.Instance, node: *runtime.Instance, child: ?*runtime.Instance) anyerror!void {
    // 1. "Let referenceChild be child."
    var reference_child = child;
    // 2. "If referenceChild is node, then set referenceChild to node's next
    // sibling."
    if (reference_child == node) reference_child = nextSibling(node);
    // 3. "Move node into this before referenceChild."
    return dom.mutation.moveNode(node, instance, reference_child);
}

/// This's node document: a document is its own.
fn nodeDocument(instance: *runtime.Instance) *runtime.Instance {
    return (interfaces.Node.get_ownerDocument(instance) catch null) orelse instance;
}

pub fn deinit(instance: *runtime.Instance) void {
    _ = instance;
    // TODO: Clean up your instance's owned resources here (strings, arrays, etc.)
}

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    // TODO: Initialize your instance state here if needed
    return instance;
}
