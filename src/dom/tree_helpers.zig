//! Tree Helper Utilities
//! Pure helper functions for common DOM tree operations.
//!
//! Adapted from dom2's tree_helpers.zig with unified DOM tree model.
//!
//! A node's children are its sibling links (first_child, last_child,
//! previous_sibling, next_sibling; lane perf2 batch 5: NodeBase keeps no
//! child list), maintained by mutation.zig.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const infra = @import("infra");
const runtime = @import("runtime");
const instance_bridge = @import("instance_bridge.zig");
const shadow_hosts = @import("shadow_hosts.zig");
const template_contents = @import("template_contents.zig");
const hook = @import("hook.zig");

// Import DOM types
// NodeBase is the single source of truth for tree structure per unified DOM tree model
const node_base = @import("node_base.zig");
pub const NodeBase = node_base.NodeBase;

// Import WebIDL interfaces for type checking/compatibility
const interfaces = @import("interfaces");
pub const Node = interfaces.Node;
pub const Element = interfaces.Element;
pub const ShadowRoot = interfaces.ShadowRoot;

// ============================================================================
// Tree Navigation Adapters
// ============================================================================
// These functions adapt our List-based child storage to dom2's pointer-based
// tree navigation patterns.

/// Get the parent node of the given node
pub fn getParentNode(node: anytype) ?*Node {
    return node.parent_node;
}

/// Get the first child of the given node
/// O(1) - Direct pointer access via sibling pointers (Phase 1 optimization)
pub fn getFirstChild(node: anytype) ?*Node {
    return node.firstChild();
}

/// Get the last child of the given node
/// O(1) - Direct pointer access via sibling pointers (Phase 1 optimization)
pub fn getLastChild(node: anytype) ?*Node {
    return node.lastChild();
}

/// Get the next sibling of the given node
/// O(1) - Direct pointer access via sibling pointers (Phase 1 optimization)
pub fn getNextSibling(node: anytype) ?*Node {
    return node.next_sibling;
}

/// Get the previous sibling of the given node
/// O(1) - Direct pointer access via sibling pointers (Phase 1 optimization)
pub fn getPreviousSibling(node: anytype) ?*Node {
    return node.previousSibling();
}

/// Get the number of children of the given node: a walk of its links
pub fn getChildCount(node: anytype) usize {
    return node.childCount();
}

/// Get child at specific index: a walk of its links
/// Returns null if index out of bounds
pub fn getChildAt(node: anytype, index: usize) ?*Node {
    return node.childAt(index);
}

/// Find the index of a child node (DOM 4.2.1: its number of preceding
/// siblings, a walk), or null when it is not `parent`'s child
pub fn getChildIndex(parent: anytype, child: anytype) ?usize {
    const actual = child.parent_node orelse return null;
    if (@intFromPtr(actual) != @intFromPtr(parent)) return null;
    return child.index();
}

// ============================================================================
// Tree Relationship Queries
// ============================================================================
// Pure functions for checking relationships between nodes

/// Check if `other` is an inclusive descendant of `node`
/// Per WHATWG DOM: An object A is an inclusive descendant of an object B,
/// if A is a descendant of B or A is B.
pub fn isInclusiveDescendant(node: anytype, other: anytype) bool {
    if (node == other) return true;
    return isDescendant(node, other);
}

/// Check if `other` is a descendant of `node`
/// Per WHATWG DOM: An object A is a descendant of an object B, if A's
/// parent is B or A's parent is a descendant of B.
pub fn isDescendant(node: anytype, other: anytype) bool {
    var current = other.parent_node;
    while (current) |parent| {
        if (parent == node) return true;
        current = parent.parent_node;
    }
    return false;
}

/// Check if `other` is an inclusive ancestor of `node`
/// Per WHATWG DOM: An object A is an inclusive ancestor of an object B,
/// if A is an ancestor of B or A is B.
pub fn isInclusiveAncestor(node: anytype, other: anytype) bool {
    if (node == other) return true;
    return isAncestor(node, other);
}

/// Check if `other` is an ancestor of `node`
/// Per WHATWG DOM: An object A is an ancestor of an object B, if B is a
/// descendant of A.
pub fn isAncestor(node: anytype, other: anytype) bool {
    return isDescendant(other, node);
}

/// Get the inclusive ancestors of a node
/// Returns a list of all ancestors including the node itself, from node up to root.
/// The list is ordered from the node to the root (node is first, root is last).
/// Caller owns the returned list and must call deinit().
pub fn getInclusiveAncestors(allocator: Allocator, node: anytype) !infra.List(*Node) {
    var ancestors = infra.List(*Node).init(allocator);
    errdefer ancestors.deinit();

    // Add the node itself
    try ancestors.append(@constCast(node));

    // Walk up the tree adding each parent
    var current = node.parent_node;
    while (current) |parent| {
        try ancestors.append(parent);
        current = parent.parent_node;
    }

    return ancestors;
}

/// Check if two nodes are siblings (share the same parent)
pub fn areSiblings(a: anytype, b: anytype) bool {
    if (a.parent_node == null or b.parent_node == null) return false;
    return a.parent_node == b.parent_node;
}

/// Check if node has any children
/// O(1) - Check its first child link
pub fn hasChildren(node: anytype) bool {
    return node.firstChild() != null;
}

/// Check if node is the root (has no parent)
pub fn isRoot(node: anytype) bool {
    return node.parent_node == null;
}

/// Check if node is a leaf (has no children)
pub fn isLeaf(node: anytype) bool {
    return node.firstChild() == null;
}

// ============================================================================
// Tree Traversal
// ============================================================================
// Iteration helpers for traversing the tree

/// Get the next node in pre-order traversal
/// Pre-order: Visit node, then children left-to-right
pub fn getNextInPreOrder(node: anytype) ?*Node {
    // If node has children, next is first child
    if (getFirstChild(node)) |first_child| {
        return first_child;
    }

    // Otherwise, traverse up to find next sibling of an ancestor
    var current = node;
    while (true) {
        if (getNextSibling(current)) |next_sibling| {
            return next_sibling;
        }

        // Move up to parent
        current = getParentNode(current) orelse return null;
    }
}

/// Get the previous node in pre-order traversal
pub fn getPreviousInPreOrder(node: anytype) ?*Node {
    // If has previous sibling, go to rightmost descendant of that sibling
    if (getPreviousSibling(node)) |prev_sibling| {
        return getRightmostDescendant(prev_sibling);
    }

    // Otherwise, parent is previous
    return getParentNode(node);
}

/// Get the rightmost (deepest last) descendant of a node
fn getRightmostDescendant(node: *const Node) *Node {
    var current: *Node = @constCast(node);
    while (getLastChild(current)) |last_child| {
        current = last_child;
    }
    return current;
}

// ============================================================================
// Text Content Extraction
// ============================================================================

/// Get the descendant text content of a node
/// Concatenates all Text node descendants in tree order
/// Caller owns returned memory
pub fn getDescendantTextContent(node: anytype, allocator: Allocator) ![]const u8 {
    var text_list = infra.List(u8).init(allocator);
    errdefer text_list.deinit();

    try collectTextContent(node, &text_list);

    return try text_list.toOwnedSlice();
}

/// Recursively collect text content from node and its descendants
fn collectTextContent(node: *const Node, list: *infra.List(u8)) !void {
    // If this is a Text node (type 3), append its content
    if (node.node_type == Node.TEXT_NODE) {
        // node_name contains the text data for Text nodes
        try list.appendSlice(node.nodeName());
    }

    // Recursively process children
    var children = node.children();
    while (children.next()) |child| {
        try collectTextContent(child, list);
    }
}

// ============================================================================
// Tree Depth and Level
// ============================================================================

/// Get the depth of a node (distance from root)
/// Root has depth 0
pub fn getDepth(node: anytype) usize {
    var depth: usize = 0;
    var current = node.parent_node;
    while (current) |parent| {
        depth += 1;
        current = parent.parent_node;
    }
    return depth;
}

/// Get the height of a tree (maximum depth of any descendant)
/// Leaf nodes have height 0
pub fn getHeight(node: anytype) usize {
    var max_height: usize = 0;

    var children = node.children();
    while (children.next()) |child| {
        const child_height = getHeight(child) + 1;
        if (child_height > max_height) {
            max_height = child_height;
        }
    }

    return max_height;
}

/// Count total number of descendants (not including self)
pub fn countDescendants(node: anytype) usize {
    var count: usize = 0;

    var children = node.children();
    while (children.next()) |child| {
        count += 1; // Count the child
        count += countDescendants(child); // Count child's descendants
    }

    return count;
}

// ============================================================================
// Performance Notes
// ============================================================================
//
// Complexity after Phase 1 (Unified DOM Tree with Sibling Pointers):
//
// | Operation              | Complexity | Reason                       |
// |------------------------|------------|------------------------------|
// | getFirstChild          | O(1)       | Direct pointer (first_child) |
// | getLastChild           | O(1)       | Direct pointer (last_child)  |
// | getParentNode          | O(1)       | Direct pointer (parent_node) |
// | getNextSibling         | O(1)       | Direct pointer (next_sibling)|
// | getPreviousSibling     | O(1)       | Direct pointer (prev_sibling)|
// | getChildCount          | O(n)       | Walk of the links            |
// | getChildAt             | O(n)       | Walk of the links            |
// | getChildIndex          | O(n)       | Walk of previous siblings    |
//
// Data Structure (lane perf2 batch 5):
// - NodeBase keeps the sibling links and no child list: the links ARE the
//   children, as in Blink, WebKit, Gecko and Lightpanda
// - Script's indexed reads go through live_collections.IndexCache (Blink's
//   CollectionIndexCache), O(1) for sequential access
// - Maintained by mutation.zig
//
// Spec references:
// - Tree: https://dom.spec.whatwg.org/#trees
// - Inclusive ancestor/descendant: https://dom.spec.whatwg.org/#concept-tree-inclusive-ancestor

// ============================================================================
// NodeIterator/TreeWalker Helper Functions
// ============================================================================

/// Get the next node in tree order, constrained within a root
/// Returns null if no next node exists within root
/// Used by NodeIterator for forward traversal
pub fn getNextNodeInTree(node: anytype, root: anytype) ?*Node {
    // If node has children, return first child
    if (getFirstChild(node)) |child| {
        return child;
    }

    // Otherwise, find next sibling (or ancestor's next sibling)
    var current = node;
    while (true) {
        // Don't go past root
        if (current == root) return null;

        // Try next sibling
        if (getNextSibling(current)) |sibling| {
            return sibling;
        }

        // Move up to parent
        const parent = getParentNode(current) orelse return null;
        if (parent == root) return null; // Don't go past root
        current = parent;
    }
}

/// Get the previous node in tree order, constrained within a root
/// Returns null if no previous node exists within root
/// Used by NodeIterator for backward traversal
pub fn getPreviousNodeInTree(node: anytype, root: anytype) ?*Node {
    // Don't go before root
    if (node == root) return null;

    // If node has previous sibling, return its last descendant
    if (getPreviousSibling(node)) |sibling| {
        return getLastInclusiveDescendant(sibling);
    }

    // Otherwise return parent (if not root)
    const parent = getParentNode(node) orelse return null;
    if (parent == root) return null;
    return parent;
}

/// Get the last inclusive descendant of a node (the node that appears last in tree order)
/// This is the node itself if it has no children, otherwise the last descendant of its last child
pub fn getLastInclusiveDescendant(node: anytype) *Node {
    var current: *Node = @constCast(node);
    while (getLastChild(current)) |last_child| {
        current = last_child;
    }
    return current;
}

/// Get the next node after to_be_removed that is an inclusive descendant of root
/// but NOT an inclusive descendant of to_be_removed
/// Used by NodeIterator.preRemoveSteps
pub fn getNextNodeNotInSubtree(to_be_removed: anytype, root: anytype) ?*Node {
    // Start from the node after to_be_removed in tree order
    var current: ?*const Node = to_be_removed;

    while (current) |node| {
        // Try to find next in tree order, but skip to_be_removed's subtree

        // If this node is to_be_removed, skip its entire subtree
        if (node == to_be_removed) {
            // Skip to next sibling or ancestor's next sibling
            var skip = node;
            while (true) {
                if (skip == root) return null;

                if (getNextSibling(skip)) |sibling| {
                    current = sibling;
                    break;
                }

                const parent = getParentNode(skip) orelse return null;
                if (parent == root) return null;
                skip = parent;
            }
            continue;
        }

        // Check if this node is in root's subtree but not in to_be_removed's subtree
        if (isInclusiveDescendant(node, root) and !isInclusiveDescendant(node, to_be_removed)) {
            return @constCast(node);
        }

        // Move to next node in tree
        current = getNextNodeInTree(node, root);
    }

    return null;
}

// ============================================================================
// Tree Traversal for Slot Algorithms
// ============================================================================

/// Get all inclusive descendants of a node in tree order (preorder, depth-first)
/// Returns a List that the caller must deinit
///
/// Tree order is defined in DOM spec as preorder, depth-first traversal:
/// 1. Visit node
/// 2. Visit first child and its descendants
/// 3. Visit next sibling and its descendants
pub fn getInclusiveDescendantsInTreeOrder(allocator: Allocator, root: anytype) !infra.List(*Node) {
    var result = infra.List(*Node).init(allocator);
    errdefer result.deinit();

    // Add root first (inclusive)
    try result.append(@constCast(root));

    // Recursively add all descendants
    try collectDescendantsInTreeOrder(&result, root);

    return result;
}

/// Helper function to recursively collect descendants
fn collectDescendantsInTreeOrder(result: *infra.List(*Node), node: *const Node) !void {
    // Visit all children in order
    var children = node.children();
    while (children.next()) |child| {
        try result.append(child);
        // Recursively visit child's descendants
        try collectDescendantsInTreeOrder(result, child);
    }
}

/// Get all descendants (not including root) in tree order
pub fn getDescendantsInTreeOrder(allocator: Allocator, root: anytype) !infra.List(*Node) {
    var result = infra.List(*Node).init(allocator);
    errdefer result.deinit();

    // Don't add root, just its descendants
    try collectDescendantsInTreeOrder(&result, root);

    return result;
}

// Tree traversal functions are tested through integration tests in
// tests/dom/slot_algorithms_test.zig since they require proper DOM tree setup

// ============================================================================
// Shadow-Including Tree Traversal (DOM §4.10.3)
// ============================================================================
// Shadow-including algorithms traverse into shadow roots to handle Shadow DOM

/// Get the shadow-including root of a node
///
/// Per DOM spec §4.10.3:
/// The shadow-including root of an object is its root's host's shadow-including root,
/// if the object's root is a shadow root; otherwise its root.
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-root
pub fn getShadowIncludingRoot(node: anytype) *Node {
    // Get the regular root
    var current = node;
    while (current.parent_node) |parent| {
        current = parent;
    }

    // If the root is a shadow root, recursively get its host's shadow-including root
    // A ShadowRoot has node_type == DOCUMENT_FRAGMENT_NODE (11)
    if (current.node_type == Node.DOCUMENT_FRAGMENT_NODE) {
        // Try to cast to ShadowRoot
        const shadow_root = @as(*ShadowRoot, @ptrCast(@alignCast(@constCast(current))));

        // Get the host element and recursively get its shadow-including root
        const host = shadow_root.get_host();
        const host_node: *const Node = @ptrCast(@alignCast(host));
        return getShadowIncludingRoot(host_node);
    }

    return @constCast(current);
}

/// Check if node A is a shadow-including descendant of node B
///
/// Per DOM spec §4.10.3:
/// An object A is a shadow-including descendant of an object B, if:
/// - A is a descendant of B, OR
/// - A's root is a shadow root AND A's root's host is a shadow-including inclusive descendant of B
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-descendant
pub fn isShadowIncludingDescendant(nodeA: anytype, nodeB: anytype) bool {
    // First check: Is A a descendant of B?
    if (isDescendant(nodeB, nodeA)) {
        return true;
    }

    // Second check: Is A's root a shadow root AND is A's root's host
    // a shadow-including inclusive descendant of B?
    var rootA = nodeA;
    while (rootA.parent_node) |parent| {
        rootA = parent;
    }

    // Check if rootA is a shadow root (DocumentFragment)
    if (rootA.node_type == Node.DOCUMENT_FRAGMENT_NODE) {
        // Cast to ShadowRoot to access host
        const shadow_root = @as(*ShadowRoot, @ptrCast(@alignCast(@constCast(rootA))));
        const host = shadow_root.get_host();
        const host_node: *const Node = @ptrCast(@alignCast(host));

        // Check if host is a shadow-including inclusive descendant of B
        return isShadowIncludingInclusiveDescendant(host_node, nodeB);
    }

    return false;
}

/// Check if node A is a shadow-including inclusive descendant of node B
///
/// Per DOM spec §4.10.3:
/// A shadow-including inclusive descendant is an object or one of its shadow-including descendants.
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-inclusive-descendant
pub fn isShadowIncludingInclusiveDescendant(nodeA: anytype, nodeB: anytype) bool {
    if (nodeA == nodeB) return true;
    return isShadowIncludingDescendant(nodeA, nodeB);
}

/// Check if node A is a shadow-including ancestor of node B
///
/// Per DOM spec §4.10.3:
/// An object A is a shadow-including ancestor of an object B,
/// if and only if B is a shadow-including descendant of A.
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-ancestor
pub fn isShadowIncludingAncestor(nodeA: anytype, nodeB: anytype) bool {
    return isShadowIncludingDescendant(nodeB, nodeA);
}

/// Check if node A is a shadow-including inclusive ancestor of node B
///
/// Per DOM spec §4.10.3:
/// A shadow-including inclusive ancestor is an object or one of its shadow-including ancestors.
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-inclusive-ancestor
pub fn isShadowIncludingInclusiveAncestor(nodeA: anytype, nodeB: anytype) bool {
    if (nodeA == nodeB) return true;
    return isShadowIncludingAncestor(nodeA, nodeB);
}

/// Get all shadow-including inclusive descendants in shadow-including tree order
///
/// Per DOM spec §4.10.3:
/// Shadow-including tree order is shadow-including preorder, depth-first traversal.
/// For each shadow host encountered, traverse that element's shadow root's node tree
/// just after the element is encountered.
///
/// Returns a list that the caller must deinit.
///
/// Spec: https://dom.spec.whatwg.org/#concept-shadow-including-tree-order
pub fn getShadowIncludingInclusiveDescendants(allocator: Allocator, root: *NodeBase) !infra.List(*NodeBase) {
    var result = infra.List(*NodeBase).init(allocator);
    errdefer result.deinit();

    // Add root first (inclusive)
    try result.append(root);

    // Recursively collect shadow-including descendants
    try collectShadowIncludingDescendants(&result, root);

    return result;
}

/// Helper: collect `node`'s shadow-including descendants in shadow-including
/// tree order (ShadowIncludingWalk). Closed roots are part of this internal
/// traversal, as are the ShadowRoot nodes themselves.
fn collectShadowIncludingDescendants(result: *infra.List(*NodeBase), node: *const NodeBase) !void {
    var walk = ShadowIncludingWalk.init(@constCast(node));
    _ = walk.next(); // `node` itself
    while (walk.next()) |descendant| try result.append(descendant);
}

/// `root`'s shadow-including inclusive descendants in shadow-including tree
/// order - "shadow-including preorder, depth-first traversal of a node tree
/// ... with for each shadow host encountered in tree, shadow-including
/// preorder, depth-first traversal of that element's shadow root's node tree
/// just after it is encountered" (DOM 4.2.2) - over the links, keeping no
/// native frame per level: the next node is a host's shadow root, else the
/// first child, else the next sibling of the nearest inclusive ancestor that
/// has one, where leaving a shadow root resumes at its host's light children
/// (found through the root's host). The recursion it replaced, one set of
/// frames a level, overflowed the native stack when a deep enough tree was
/// moved into or out of a document (lane crash1 batch 3; the zero-crashes
/// rule) - Blink's ContainerNode::NotifyNodeInsertedInternal walks
/// NodeTraversal::InclusiveDescendantsOf in the same loop.
///
/// The walk reads each next node when it hands out the current one: a caller
/// whose steps can change the tree collects the nodes first, as
/// getShadowIncludingInclusiveDescendants does.
pub const ShadowIncludingWalk = HostedWalk(.shadow_trees);

/// `ShadowIncludingWalk` that goes into a template's contents too, just after the template: every node
/// that has `root` as a host-including inclusive ancestor (DOM 4.2.2). No algorithm of the DOM's walks
/// this way; an algorithm that a template's own steps begin again for its contents does, in one loop.
pub const HostIncludingWalk = HostedWalk(.shadow_trees_and_contents);

fn HostedWalk(comptime into: enum { shadow_trees, shadow_trees_and_contents }) type {
    return struct {
        const Self = @This();

        root: *NodeBase,
        upcoming: ?*NodeBase,
        /// How many shadow roots, and template contents, of the walk's own `upcoming` is under.
        shadows: u32 = 0,
        /// Whether the node `next` last handed out is in a shadow tree, or template contents, that the walk
        /// entered: its tree scope is that one's, whatever tree `root` is in.
        in_shadow: bool = false,

        pub fn init(root: *NodeBase) Self {
            return .{ .root = root, .upcoming = root };
        }

        /// Inline, with `after`: a mutation's walk keeps its state in registers (lane ins653 D23).
        pub inline fn next(self: *Self) ?*NodeBase {
            const node = self.upcoming orelse return null;
            if (builtin.is_test) walk_count.handedOut();
            self.in_shadow = self.shadows != 0;
            self.upcoming = self.after(node);
            return node;
        }

        inline fn after(self: *Self, node: *NodeBase) ?*NodeBase {
            // A host's shadow tree comes just after it, before its children.
            if (node.is_shadow_host) {
                if (shadowRootForHost(node)) |shadow| {
                    self.shadows += 1;
                    return shadow;
                }
            }
            if (into == .shadow_trees_and_contents) if (templateContentsOf(node)) |contents| {
                self.shadows += 1;
                return contents;
            };
            if (node.firstChild()) |child| return child;
            return self.afterChildren(node);
        }

        /// The node after `node` and everything under it.
        inline fn afterChildren(self: *Self, node: *NodeBase) ?*NodeBase {
            var at = node;
            while (at != self.root) {
                if (at.next_sibling) |sibling| return sibling;
                if (at.parent_node) |parent| {
                    at = parent;
                    continue;
                }
                // `at` is a shadow root the walk entered from its host: the
                // host's light children follow its shadow tree.
                const host = (if (into == .shadow_trees) hostOfShadowRoot(at) else hostOf(at)) orelse return null;
                self.shadows -= 1;
                if (host.firstChild()) |child| return child;
                at = host;
            }
            return null;
        }

        /// Leaves out what is under `node`, the node `next` last handed out: its
        /// shadow tree and its children.
        pub fn passOver(self: *Self, node: *NodeBase) void {
            if (into != .shadow_trees) @compileError("passOver leaves out no template's contents");
            // `next` has gone on from it already: into its shadow tree, for a host,
            // or to its first child.
            if (node.is_shadow_host and shadowRootForHost(node) != null) {
                self.shadows -= 1;
            } else if (node.firstChild() == null) {
                // Or past it, out of the shadow trees it is the last node of.
                return;
            }
            self.upcoming = self.afterChildren(node);
        }
    };
}

/// A test's count of the nodes every ShadowIncludingWalk hands out: how often a mutation walks the
/// subtree it moves (lane ins653 D18). It exists in test builds only: a build that is not a test has
/// neither the variable nor the add.
pub const walk_count = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: hook.Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    inline fn handedOut() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {};

/// The template whose contents `node` is, or the host of the shadow root `node`; null for any other node.
fn hostOf(node: *const NodeBase) ?*NodeBase {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const instance = node.registeredInstance() orelse return null;
    return instance_bridge.getNodeBase(template_contents.host(instance) orelse return null);
}

/// The contents of the template `node`, or null for any other node.
pub fn templateContentsOf(node: *const NodeBase) ?*NodeBase {
    if (node.node_type != NodeBase.ELEMENT_NODE) return null;
    const instance = node.registeredInstance() orelse return null;
    if (instance.vtable != &interfaces.HTMLTemplateElement.vtable) return null;
    return instance_bridge.getNodeBase(template_contents.contentOf(instance) orelse return null);
}

/// The host of the shadow root `node`, or null for any other node.
fn hostOfShadowRoot(node: *const NodeBase) ?*NodeBase {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const object = instance_bridge.getInstance(@constCast(node)) orelse return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(object));
    if (instance.stateAs(interfaces.ShadowRoot.State) == null) return null;
    const host = interfaces.ShadowRoot.get_host(instance) catch return null;
    return instance_bridge.getNodeBase(host);
}

/// Internal shadow edge of an element, including a closed root. The bridge
/// owns the NodeBase association; no cast between NodeBase and an IDL state
/// layout or script-facing shadowRoot getter is needed.
pub fn shadowRootForHost(node: *const NodeBase) ?*NodeBase {
    if (node.node_type != NodeBase.ELEMENT_NODE) return null;
    const instance_ptr = instance_bridge.getInstance(@constCast(node)) orelse return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    const shadow = shadow_hosts.rootForHost(instance) orelse return null;
    return instance_bridge.getNodeBase(shadow);
}

/// The nodes a DescendantSnapshot keeps in its caller's buffer before it allocates: a
/// leaf, a paragraph, a list item or a table row of a few cells fits (GitHub #674).
pub const snapshot_inline_capacity = 32;

/// How much larger each block of a DescendantSnapshot is than the one it replaces, so a large
/// subtree's list moves a few times only: 128 nodes, 512, 2,048.
const growth = 4;

/// `root`'s shadow-including descendants - inclusive or not - in shadow-including tree
/// order (ShadowIncludingWalk), taken before any step over them runs: what DOM insert step
/// 7.7 and remove step 14 walk, since a step can change the tree. The first
/// `snapshot_inline_capacity` nodes go to a buffer the caller declares, and past it all of
/// them to the heap (GitHub #674; the infra.List it replaced allocated from the fifth node).
pub const DescendantSnapshot = struct {
    /// Where the nodes are: the caller's buffer, or a block from the heap once they outgrew it.
    slots: []*NodeBase,
    len: usize = 0,
    /// Whether `slots` is the heap's.
    on_heap: bool = false,

    pub const Which = enum { inclusive, exclusive };

    /// An empty snapshot a walk of the caller's own fills (`append`): the mutation algorithms
    /// take the nodes in the walk that connects them (dom.mutation insertedSubtree).
    pub fn init(inline_nodes: *[snapshot_inline_capacity]*NodeBase) DescendantSnapshot {
        return .{ .slots = inline_nodes };
    }

    /// The snapshot of `root`'s descendants (`which`: with `root` first, or without it),
    /// in `inline_nodes` while they fit. The caller deinits it.
    pub fn take(
        allocator: Allocator,
        inline_nodes: *[snapshot_inline_capacity]*NodeBase,
        root: *NodeBase,
        which: Which,
    ) Allocator.Error!DescendantSnapshot {
        var snapshot: DescendantSnapshot = .init(inline_nodes);
        errdefer snapshot.deinit(allocator);
        var walk = ShadowIncludingWalk.init(root);
        if (which == .exclusive) _ = walk.next();
        while (walk.next()) |node| try snapshot.append(allocator, node);
        return snapshot;
    }

    pub inline fn append(self: *DescendantSnapshot, allocator: Allocator, node: *NodeBase) Allocator.Error!void {
        if (self.len == self.slots.len) try self.grow(allocator);
        self.slots[self.len] = node;
        self.len += 1;
    }

    /// A block `growth` times as large, with the nodes so far.
    fn grow(self: *DescendantSnapshot, allocator: Allocator) Allocator.Error!void {
        @branchHint(.unlikely);
        const larger = try allocator.alloc(*NodeBase, self.slots.len * growth);
        @memcpy(larger[0..self.len], self.slots[0..self.len]);
        self.deinit(allocator);
        self.slots = larger;
        self.on_heap = true;
    }

    /// Whether the snapshot is still `root`'s descendants (`which`), in order: what a caller that
    /// took it before other steps ran asserts in a Debug build.
    pub fn stands(self: *const DescendantSnapshot, root: *NodeBase, which: Which) bool {
        var walk = ShadowIncludingWalk.init(root);
        if (which == .exclusive) _ = walk.next();
        for (self.nodes()) |node| if (walk.next() != node) return false;
        return walk.next() == null;
    }

    /// The nodes, in shadow-including tree order.
    pub fn nodes(self: *const DescendantSnapshot) []const *NodeBase {
        return self.slots[0..self.len];
    }

    /// Whether the nodes outgrew the caller's buffer.
    pub fn onHeap(self: *const DescendantSnapshot) bool {
        return self.on_heap;
    }

    pub fn deinit(self: *DescendantSnapshot, allocator: Allocator) void {
        if (self.on_heap) allocator.free(self.slots);
    }
};

/// Get all shadow-including descendants (not including root) in shadow-including tree order
pub fn getShadowIncludingDescendants(allocator: Allocator, root: *NodeBase) !infra.List(*NodeBase) {
    var result = infra.List(*NodeBase).init(allocator);
    errdefer result.deinit();

    // Don't add root, just collect its shadow-including descendants
    try collectShadowIncludingDescendants(&result, root);

    return result;
}
