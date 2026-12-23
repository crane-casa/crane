//! DOM 5.2 "boundary point" position: whether one boundary point is before,
//! equal to, or after another in the same tree.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-range-bp-position
//!
//! Generic over the tree it walks, so the algorithm is pinned here on a fake
//! tree and run on the DOM through the adapter its caller supplies (Range
//! reads parents and siblings through `interfaces.Node`). A `Tree` declares:
//!
//!   pub const Node: type             - compared with ==
//!   pub fn parent(Node) ?Node
//!   pub fn index(Node) u32           - the node's index among its siblings
//!   pub fn previous(Node) ?Node      - the sibling before the node, and
//!   pub fn next(Node) ?Node            the one after it (`positionInTree`)

const std = @import("std");
const NodeBase = @import("node_base.zig").NodeBase;

pub const Position = enum { before, equal, after };

/// The tree of nodes, by their own links.
pub const Links = struct {
    pub const Node = *const NodeBase;
    pub inline fn parent(node: Node) ?Node {
        return node.parent_node;
    }
    pub inline fn previous(node: Node) ?Node {
        return node.previousSibling();
    }
    pub inline fn next(node: Node) ?Node {
        return node.next_sibling;
    }
};

/// The position of the boundary point (node_a, offset_a) relative to
/// (node_b, offset_b). The two nodes have the same root.
pub fn position(comptime Tree: type, node_a: Tree.Node, offset_a: u32, node_b: Tree.Node, offset_b: u32) Position {
    // Step 1: "Assert: nodeA and nodeB have the same root." The callers check.

    // Step 2: "If nodeA is nodeB, then return equal if offsetA is offsetB,
    // before if offsetA is less than offsetB, and after if offsetA is greater
    // than offsetB."
    if (node_a == node_b) {
        if (offset_a == offset_b) return .equal;
        return if (offset_a < offset_b) .before else .after;
    }

    // Step 3: "If nodeA is following nodeB, then if the position of (nodeB,
    // offsetB) relative to (nodeA, offsetA) is before, return after, and if
    // it is after, return before." The swapped call cannot recurse again:
    // nodeB precedes nodeA, so nodeB is not following nodeA.
    if (isFollowing(Tree, node_a, node_b)) {
        return switch (position(Tree, node_b, offset_b, node_a, offset_a)) {
            .before => .after,
            .after => .before,
            .equal => .equal,
        };
    }

    // Step 4: "If nodeA is an ancestor of nodeB:"
    if (isAncestor(Tree, node_a, node_b)) {
        // Step 4.1: "Let child be nodeB."
        var child = node_b;
        // Step 4.2: "While child is not a child of nodeA, set child to its
        // parent."
        while (Tree.parent(child)) |parent| {
            if (parent == node_a) break;
            child = parent;
        }
        // Step 4.3: "If child's index is less than offsetA, then return
        // after."
        if (Tree.index(child) < offset_a) return .after;
    }

    // Step 5: "Return before."
    return .before;
}

/// `position` of two boundary points whose nodes may have different roots:
/// null then, which is the question every caller asks first.
///
/// The steps of `position` climb from both nodes for each thing they ask:
/// whether one follows the other, whether one is above the other, and which
/// child of it the other is below. Here one climb from each finds its root
/// and its depth, and a second one the nearest ancestor of both. An index is
/// compared by going back no more siblings than the offset it is compared
/// with, and two siblings by looking from both for the other.
pub fn positionInTree(comptime Tree: type, node_a: Tree.Node, offset_a: u32, node_b: Tree.Node, offset_b: u32) ?Position {
    // Step 2.
    if (node_a == node_b) return if (offset_a == offset_b) .equal else if (offset_a < offset_b) .before else .after;
    var depth_a: usize = 0;
    var depth_b: usize = 0;
    var root_a = node_a;
    while (Tree.parent(root_a)) |above| : (depth_a += 1) root_a = above;
    var root_b = node_b;
    while (Tree.parent(root_b)) |above| : (depth_b += 1) root_b = above;
    if (root_a != root_b) return null;

    var a = node_a;
    var b = node_b;
    var under_a: ?Tree.Node = null;
    var under_b: ?Tree.Node = null;
    while (depth_a > depth_b) : (depth_a -= 1) {
        under_a = a;
        a = Tree.parent(a).?;
    }
    while (depth_b > depth_a) : (depth_b -= 1) {
        under_b = b;
        b = Tree.parent(b).?;
    }
    if (a == b) {
        // Step 4: node A is an ancestor of node B, and `under_b` its child on the way down: "If child's index is less than offsetA, then
        // return after." Step 5: "Return before."
        if (under_b) |child| return if (isBefore(Tree, child, offset_a)) .after else .before;
        // Step 3: node B is an ancestor of node A, which follows it: the same of the two the other way round.
        return if (isBefore(Tree, under_a.?, offset_b)) .before else .after;
    }
    // Neither is above the other: the one whose ancestor comes first among its siblings is before the other (steps 3 and 5).
    while (true) {
        const above_a = Tree.parent(a).?;
        const above_b = Tree.parent(b).?;
        if (above_a == above_b) return if (comesFirst(Tree, a, b)) .before else .after;
        a = above_a;
        b = above_b;
    }
}

/// Where one node of a tree is, seen from another.
pub const Side = enum { above, below, before, after };

/// Where `other` is, seen from `node`, which is another one: `.above` when it is an ancestor, `.below` when it is a descendant, and else by
/// tree order. Null when the two are in different trees.
///
/// `positionInTree`'s climb. Two children of one parent, which is what a sort compares most, need none.
pub fn sideInTree(comptime Tree: type, node: Tree.Node, other: Tree.Node) ?Side {
    var at = node;
    var other_at = other;
    if (Tree.parent(node) == null or Tree.parent(node) != Tree.parent(other)) {
        var depth: usize = 0;
        var other_depth: usize = 0;
        var root = node;
        while (Tree.parent(root)) |above| : (depth += 1) root = above;
        var other_root = other;
        while (Tree.parent(other_root)) |above| : (other_depth += 1) other_root = above;
        if (root != other_root) return null;
        for (@min(depth, other_depth)..depth) |_| at = Tree.parent(at).?;
        for (@min(depth, other_depth)..other_depth) |_| other_at = Tree.parent(other_at).?;
        if (at == other_at) return if (depth > other_depth) .above else .below;
        while (Tree.parent(at).? != Tree.parent(other_at).?) {
            at = Tree.parent(at).?;
            other_at = Tree.parent(other_at).?;
        }
    }
    return if (comesFirst(Tree, other_at, at)) .before else .after;
}

/// Whether `child`'s index is less than `offset`.
fn isBefore(comptime Tree: type, child: Tree.Node, offset: u32) bool {
    var at = child;
    for (0..offset) |_| at = Tree.previous(at) orelse return true;
    return false;
}

/// Whether `a` stands before `b`, another child of the same parent.
fn comesFirst(comptime Tree: type, a: Tree.Node, b: Tree.Node) bool {
    var after_a = Tree.next(a);
    var after_b = Tree.next(b);
    while (true) {
        const past_a = after_a orelse return false;
        if (past_a == b) return true;
        const past_b = after_b orelse return true;
        if (past_b == a) return false;
        after_a = Tree.next(past_a);
        after_b = Tree.next(past_b);
    }
}

/// "An object A is an ancestor of an object B if and only if B is a
/// descendant of A" - strictly: a node is not its own ancestor.
pub fn isAncestor(comptime Tree: type, ancestor: Tree.Node, node: Tree.Node) bool {
    var current = Tree.parent(node);
    while (current) |c| : (current = Tree.parent(c)) {
        if (c == ancestor) return true;
    }
    return false;
}

/// "An object A is following an object B if A and B are in the same tree and
/// A comes after B in tree order" - preorder, depth-first. False for nodes in
/// different trees.
pub fn isFollowing(comptime Tree: type, a: Tree.Node, b: Tree.Node) bool {
    if (a == b) return false;

    // Bring both to the same depth; if they meet, one is the other's
    // ancestor, and a descendant follows its ancestors.
    const depth_a = depthOf(Tree, a);
    const depth_b = depthOf(Tree, b);
    var x = a;
    var y = b;
    var d = depth_a;
    while (d > depth_b) : (d -= 1) x = Tree.parent(x).?;
    d = depth_b;
    while (d > depth_a) : (d -= 1) y = Tree.parent(y).?;
    if (x == y) return depth_a > depth_b;

    // Climb in step to the children of the common ancestor; their indices
    // order the two subtrees.
    while (true) {
        const px = Tree.parent(x);
        const py = Tree.parent(y);
        if (px == py) {
            // No common ancestor: different trees.
            if (px == null) return false;
            return Tree.index(x) > Tree.index(y);
        }
        x = px.?;
        y = py.?;
    }
}

fn depthOf(comptime Tree: type, node: Tree.Node) usize {
    var depth: usize = 0;
    var current = Tree.parent(node);
    while (current) |c| : (current = Tree.parent(c)) depth += 1;
    return depth;
}

// ============================================================================
// Tests
// ============================================================================

const Fake = struct {
    const N = struct { parent: ?*N = null, index: u32 = 0 };
    pub const Node = *N;
    pub fn parent(n: Node) ?Node {
        return n.parent;
    }
    pub fn index(n: Node) u32 {
        return n.index;
    }
};

/// root
/// |- a          (index 0)
/// |  |- a0      (index 0)
/// |  `- a1      (index 1)
/// `- b          (index 1)
const Sample = struct {
    root: Fake.N = .{},
    a: Fake.N = .{ .index = 0 },
    a0: Fake.N = .{ .index = 0 },
    a1: Fake.N = .{ .index = 1 },
    b: Fake.N = .{ .index = 1 },

    fn link(t: *Sample) void {
        t.a.parent = &t.root;
        t.b.parent = &t.root;
        t.a0.parent = &t.a;
        t.a1.parent = &t.a;
    }
};

fn pos(a: *Fake.N, oa: u32, b: *Fake.N, ob: u32) Position {
    return position(Fake, a, oa, b, ob);
}

test "boundary point position: the same node compares offsets" {
    var t: Sample = .{};
    t.link();
    try std.testing.expectEqual(Position.before, pos(&t.a0, 0, &t.a0, 1));
    try std.testing.expectEqual(Position.equal, pos(&t.a0, 2, &t.a0, 2));
    try std.testing.expectEqual(Position.after, pos(&t.a0, 3, &t.a0, 1));
}

test "boundary point position: A following B, neither an ancestor of the other" {
    var t: Sample = .{};
    t.link();
    // b comes after a0 in tree order, whatever the offsets.
    try std.testing.expectEqual(Position.after, pos(&t.b, 0, &t.a0, 5));
    try std.testing.expectEqual(Position.before, pos(&t.a0, 5, &t.b, 0));
    // Siblings: a1 follows a0.
    try std.testing.expectEqual(Position.after, pos(&t.a1, 0, &t.a0, 9));
    try std.testing.expectEqual(Position.before, pos(&t.a0, 9, &t.a1, 0));
}

test "boundary point position: A an ancestor of B" {
    var t: Sample = .{};
    t.link();
    // (root, 1) is between a and b: after anything inside a.
    try std.testing.expectEqual(Position.after, pos(&t.root, 1, &t.a0, 0));
    // (root, 0) is before a: before anything inside it.
    try std.testing.expectEqual(Position.before, pos(&t.root, 0, &t.a0, 0));
    // (a, 1) is between a0 and a1: after a0's contents, before a1's.
    try std.testing.expectEqual(Position.after, pos(&t.a, 1, &t.a0, 4));
    try std.testing.expectEqual(Position.before, pos(&t.a, 1, &t.a1, 0));
}

test "boundary point position: B an ancestor of A" {
    var t: Sample = .{};
    t.link();
    try std.testing.expectEqual(Position.before, pos(&t.a0, 0, &t.root, 1));
    try std.testing.expectEqual(Position.after, pos(&t.a0, 0, &t.root, 0));
    try std.testing.expectEqual(Position.before, pos(&t.a0, 4, &t.a, 1));
    try std.testing.expectEqual(Position.after, pos(&t.a1, 0, &t.a, 1));
}

test "following: tree order, and nothing across trees" {
    var t: Sample = .{};
    t.link();
    var other: Fake.N = .{};
    try std.testing.expect(isFollowing(Fake, &t.a0, &t.root));
    try std.testing.expect(!isFollowing(Fake, &t.root, &t.a0));
    try std.testing.expect(isFollowing(Fake, &t.b, &t.a1));
    try std.testing.expect(!isFollowing(Fake, &t.a1, &t.b));
    try std.testing.expect(!isFollowing(Fake, &t.a, &t.a));
    try std.testing.expect(!isFollowing(Fake, &other, &t.a));
    try std.testing.expect(!isFollowing(Fake, &t.a, &other));
}

/// A tree with every link that `positionInTree` reads.
const Linked = struct {
    const N = struct { parent: ?*N = null, previous: ?*N = null, next: ?*N = null, last: ?*N = null };
    pub const Node = *N;
    pub fn parent(n: Node) ?Node {
        return n.parent;
    }
    pub fn previous(n: Node) ?Node {
        return n.previous;
    }
    pub fn next(n: Node) ?Node {
        return n.next;
    }
    pub fn index(n: Node) u32 {
        var count: u32 = 0;
        var at = n.previous;
        while (at) |before| : (at = before.previous) count += 1;
        return count;
    }
    fn append(under: Node, n: Node) void {
        n.* = .{ .parent = under, .previous = under.last };
        if (under.last) |last| last.next = n;
        under.last = n;
    }
};

test "one climb from each node gives the position that the standard's steps give, and none across trees" {
    var random: std.Random.DefaultPrng = .init(std.testing.random_seed);
    for (0..200) |_| {
        // Two trees of random shapes: deep ones, flat ones and between.
        var nodes: [24]Linked.N = undefined;
        const other: usize = nodes.len - 4;
        const near = random.random().uintLessThan(usize, 24) + 1;
        for (&nodes, 0..) |*node, i| {
            const first: usize = if (i < other) 0 else other;
            node.* = .{};
            if (i != first) Linked.append(&nodes[@max(first, i -| (random.random().uintLessThan(usize, near) + 1))], node);
        }
        for (&nodes, 0..) |*a, i| for (&nodes, 0..) |*b, j| for (0..3) |offset_a| for (0..3) |offset_b| {
            const wanted: ?Position = if ((i < other) != (j < other)) null else position(Linked, a, @intCast(offset_a), b, @intCast(offset_b));
            try std.testing.expectEqual(wanted, positionInTree(Linked, a, @intCast(offset_a), b, @intCast(offset_b)));
            if (a == b) continue;
            const side: ?Side = if (wanted == null) null else if (isAncestor(Linked, b, a)) .above else if (isAncestor(Linked, a, b)) .below else if (isFollowing(Linked, a, b)) .before else .after;
            try std.testing.expectEqual(side, sideInTree(Linked, a, b));
        };
    }
}
