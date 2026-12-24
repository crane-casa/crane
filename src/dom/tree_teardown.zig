//! Freeing a tree's descendants leaves first: a bounded number at a time for
//! a detached tree (`freeDescendants`), or all of them for a node's own
//! teardown (`freeAllDescendants`, Node.deinit) - in constant stack either
//! way, whatever the tree's depth.
//!
//! A tree nothing owns any more - its root's total of held nodes is zero, so
//! no node of it has a wrapper (a wrapper holds its node: refcount step 7) -
//! is freed by its root's teardown, which walks the whole subtree. For a tree of
//! thousands of nodes that is one long pause wherever it runs. The agent's
//! deferred teardown queue (runtime.gc.DeferredTeardown) frees such a tree in
//! slices instead: `freeDescendants` frees at most a budget of the root's
//! descendants, leaves first, and the caller frees the root itself through its
//! own teardown once it has no children left.
//!
//! Each node goes the way the tree's teardown would free it: unlinked from its
//! parent (a garbage tree no script can reach - no removing steps, no mutation
//! records), then through Node's destruction hook (dom.node_creation, the
//! teardown a tree runs for each child, `Node.deinitNodeByType`) - or, when
//! its type and its own words say that hook would find nothing to do, straight
//! back to the heap (dom.plain_teardown). A node freed
//! with no children is freed alone, so the slice never recurses. Nodes leave
//! from the end of each child list - an O(1) pop - post-order: a parent goes
//! only after its last child. What a node holds outside its child list - a
//! host's shadow tree, a template's contents - goes before it too, node by
//! node (`treeInside`): only the emptied root is left for the host's own
//! teardown. Left to that whole, each tree inside another was a set of frames,
//! and 32,768 shadow trees in one another overflowed the stack (GitHub #836).
//!
//! Blink sweeps a dead Oilpan heap incrementally; WebKit's
//! `ContainerNode::removeDetachedChildren` unlinks children before they are
//! deref'd, which is the order this keeps.
//!
//! Engine-neutral: the queue's steps (the engine adapter's today, a
//! reference-counted DOM's later) decide whether the tree may still be freed,
//! and call this to free it.

const std = @import("std");
const runtime = @import("runtime");
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;
const node_rare_data = @import("node_rare_data.zig");
const node_steps = @import("node_steps.zig");
const character_data = @import("character_data.zig");
const instance_bridge = @import("instance_bridge.zig");
const node_creation = @import("node_creation.zig");
const refcount = @import("refcount.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");
const plain_teardown = @import("plain_teardown.zig");
const template_contents = @import("template_contents.zig");

const SlabAllocator = runtime.SlabAllocator;

/// The agent's queue these trees wait in (runtime.gc.DeferredTeardown), for
/// the host code that owns it and reaches the runtime only through the DOM
/// (html.AgentHost).
pub const DeferredTeardown = runtime.gc.DeferredTeardown;

/// Where the last slice stopped: the node to descend from next (the child
/// before the last one freed, or its parent), by slab generation.
pub const Position = DeferredTeardown.Position;

/// What a walk freed.
pub const Freed = struct {
    /// How many nodes left the tree.
    nodes: usize = 0,
    /// Of those, how many went without their destruction chain
    /// (dom.plain_teardown).
    plain: usize = 0,
};

/// Free at most `budget` of `root`'s descendants, leaves first, never `root`
/// itself; `position` carries the place between calls (start it empty).
/// Returns how many were freed. `root` has no children left when
/// `root.first_child == null` afterwards.
pub fn freeDescendants(root: *NodeBase, position: *Position, budget: usize) Freed {
    // Node's own teardown of a node that has no children now: its type's
    // deinit, its registries, its storage when no wrapper holds it - and the
    // end of its creator's reference, should it still have one (a collected
    // tree's nodes go the way an uninserted node goes:
    // dom.node_creation.destroyUninserted). (Node.deinit marks the node's
    // teardown begun, which every hold on it reads as gone - at the real
    // free, as it must.)
    const walk = freeLeavesFirst(root, resumePoint(root, position.*), budget, &node_creation.destroyUninserted);
    position.* = if (walk.at == root) .{} else positionOf(walk.at);
    return walk.freed;
}

/// Free EVERY descendant of `root`, leaves first, each through `free` - the
/// teardown a tree runs for a child (Node.deinitNodeByType) - and never
/// `root` itself, whose own teardown is the caller's. Returns how many were
/// freed.
///
/// A tree's teardown at any depth in constant stack: each node is unlinked
/// from its parent and freed only once it has no children left, so its own
/// teardown has no subtree to walk and never reaches this again for the same
/// tree. Node.deinit frees its subtree this way. It used to call each child's
/// teardown, which called its children's: one set of frames per tree level,
/// and a 10,000-deep tree overflowed the stack (lane crash1's sweep: a
/// SIGSEGV at the tree's teardown, the zero-crashes rule).
///
/// WebKit unlinks every child from its container - parent, siblings - before
/// the child's last reference goes (ContainerNodeAlgorithms.cpp
/// removeDetachedChildrenInContainer); its earlier deletion queue, which
/// Blink shared until Oilpan, never destroyed a node inside its parent's
/// destruction: "We have to tell all children that their parent has died",
/// and the children joined one queue, "Reuse the nextSibling pointer for this
/// purpose" (ContainerNodeAlgorithms.h addChildNodesToDeletionQueue, WebKit
/// 11c11fd3c856). Blink's Oilpan finalizes each node on its own, so no
/// destructor walks a subtree. Here the tree's links are the queue: the walk
/// descends to the last leaf, frees it, and climbs - no list, no allocation.
pub fn freeAllDescendants(root: *NodeBase, free: *const fn (*runtime.Instance) void) Freed {
    // Node's own teardown asks of every node, and nearly none has children.
    // (What it hosted went with its type's teardown, which ran before.)
    if (root.firstChild() == null) return .{};
    return freeLeavesFirst(root, root, std.math.maxInt(usize), free).freed;
}

/// A tree that `host`, which has no child left, holds outside its child list - its shadow tree, its template contents - and
/// that goes with it, while there is anything below its root. Null for nearly every node. The walk goes into it next, so the
/// tree scope that it is ends here.
fn treeInside(host: *NodeBase) ?*NodeBase {
    var roots: [2]?*NodeBase = undefined;
    for (refcount.hostedRoots(host, &roots)) |maybe| {
        const inside = maybe orelse continue;
        if (inside.firstChild() == null) continue;
        const goes = if (host.is_shadow_host) refcount.goesWithItsHost(inside) else template_contents.goesWithItsTemplate(host.instance(), inside.instance());
        if (!goes) continue;
        tree_ordered_map.scopeEnds(inside);
        return inside;
    }
    return null;
}

const Walk = struct {
    freed: Freed = .{},
    /// Where the walk goes on: the child before the last one freed, or its parent.
    at: *NodeBase,
};

/// The walk both teardowns share: from `start` (in `root`'s tree), free at
/// most `budget` of `root`'s descendants, leaves first, never `root`. A node
/// with nothing to end is freed as it stands (dom.plain_teardown), every other
/// one through `free`, which finds the books the plain ones owe settled. A host
/// is none of the first, so only the others are asked for a tree inside them.
fn freeLeavesFirst(root: *NodeBase, start: *NodeBase, budget: usize, free: *const fn (*runtime.Instance) void) Walk {
    var at = start;
    // The most common tree is one node.
    if (at == root and root.firstChild() == null and !root.is_shadow_host) at = treeInside(root) orelse return .{ .at = root };
    // A tree scope that ends with the tree names its elements by their addresses.
    tree_ordered_map.scopeEnds(root);
    var slice = plain_teardown.Slice.begin(root);
    // The nodes that took their chain. The slice counts the others, and with a template its contents that nothing is in.
    var chained: usize = 0;
    while (slice.plain + chained < budget) {
        while (at.lastChild()) |child| at = child;
        if (at == root) {
            at = treeInside(root) orelse {
                // A host's shadow root goes as the last of its tree, where nothing else hangs from it.
                if (root.is_shadow_host) _ = slice.freeShadowRoot(root, .ask);
                break;
            };
            continue;
        }
        const parent = at.parent_node orelse {
            // Nothing is left in a tree inside `at`'s host: the host goes next, and `at` with it.
            at = refcount.hostIncludingParent(at) orelse break;
            continue;
        };
        const instance = at.registeredInstance();
        if (instance) |standing| if (slice.free(parent, at, standing)) |next| {
            at = next;
            continue;
        };
        if (instance != null) {
            if (treeInside(at)) |inside| {
                at = inside;
                continue;
            }
            if (at.is_shadow_host and slice.freeShadowRoot(at, .ask)) continue;
        }
        unlinkLastChild(parent, at);
        if (instance) |standing| {
            slice.settle();
            free(standing);
            slice.chainRan();
        }
        chained += 1;
        at = parent;
    }
    slice.settle();
    return .{ .freed = .{ .nodes = slice.plain + chained, .plain = slice.plain }, .at = at };
}

/// How many nodes `root`'s tree holds, counting at most `cap` - an estimate
/// for the queue's memory bound, cheap next to freeing them.
pub fn countUpTo(root: *NodeBase, cap: usize) usize {
    var count: usize = 1;
    var at: *NodeBase = root;
    while (count < cap) {
        if (at.firstChild()) |child| {
            at = child;
        } else {
            while (at != root and at.next_sibling == null) at = at.parent_node orelse return count;
            if (at == root) return count;
            at = at.next_sibling.?;
        }
        count += 1;
    }
    return count;
}

/// A tree's size for its queueing (`measureUpTo`).
pub const Measure = struct {
    /// Nodes walked: the tree's, or the cap.
    nodes: usize,
    /// What those nodes hold of their Browser's DOM memory (`countedBytes`).
    bytes: usize,
    /// The lowest slab generation among the tree's nodes - when the tree was
    /// begun, as far as its oldest node says (runtime.SlabAllocator stamps
    /// every Instance from a monotonic counter) - for the deferred teardown
    /// queue's fresh rule (runtime.gc.DeferredTeardown: a tree made inside
    /// the running callback may be freed at a binding's return into its
    /// script). 0, `SlabAllocator.dead_generation`, when the walk cannot
    /// vouch for every node: it stopped at its cap, or met a node with no
    /// registered Instance. Unknown is OLD: "fresh" is proven, never assumed
    /// (lane mem1).
    min_generation: u64,

    /// Of no node yet: `weigh` adds each.
    pub const none: Measure = .{ .nodes = 0, .bytes = 0, .min_generation = std.math.maxInt(u64) };

    /// `node`, registered as `instance`, that is freed as `plain` says (plain_teardown.untouched), for a walk that meets
    /// every node of the tree anyway: what `countedBytes` sums for a node with no rare block.
    pub inline fn weigh(self: *Measure, node: *const NodeBase, instance: *const runtime.Instance, plain: *const plain_teardown.Plain) void {
        self.nodes += 1;
        self.bytes += plain.storage_bytes;
        if (node.child_facts.leaf) self.bytes += character_data.Data.ofLeaf(node).countedBytes();
        self.min_generation = @min(self.min_generation, SlabAllocator.generationOf(instance));
    }

    pub inline fn join(self: *Measure, other: Measure) void {
        self.nodes += other.nodes;
        self.bytes += other.bytes;
        self.min_generation = @min(self.min_generation, other.min_generation);
    }
};

/// `countUpTo` that also sums what each node it counts holds of its Browser's
/// DOM memory (runtime.BrowserScope.dom_memory): the one walk a garbage tree's
/// queueing makes (dom.refcount_teardown.settle), which weighs the tree for
/// the queue's memory bound and names the bytes that leave the figure the
/// engine is told (runtime.gc.DeferredTeardown.Dying). Read-only. Past `cap`
/// nodes the rest of the tree is neither counted nor summed: its bytes stay
/// in the figure until its slices free them, as every tree's did before.
pub fn measureUpTo(root: *NodeBase, cap: usize) Measure {
    var measure: Measure = .{ .nodes = 0, .bytes = 0, .min_generation = std.math.maxInt(u64) };
    add(&measure, root);
    var at: *NodeBase = root;
    while (measure.nodes < cap) {
        if (at.firstChild()) |child| {
            at = child;
        } else {
            while (at != root and at.next_sibling == null) at = at.parent_node orelse return measure;
            if (at == root) return measure;
            at = at.next_sibling.?;
        }
        add(&measure, at);
    }
    // Stopped at the cap: the rest of the tree is not vouched for.
    if (at.firstChild() != null or at != root and !isLastInTree(at, root)) measure.min_generation = runtime.SlabAllocator.dead_generation;
    return measure;
}

/// One node of the tree: its bytes, and its slab generation - or
/// `dead_generation` (0, the lowest: OLD) for one with no registered Instance.
inline fn add(measure: *Measure, node: *const NodeBase) void {
    measure.nodes += 1;
    const instance = node.registeredInstance() orelse {
        measure.min_generation = SlabAllocator.dead_generation;
        return;
    };
    measure.bytes += countedBytes(node, instance);
    measure.min_generation = @min(measure.min_generation, SlabAllocator.generationOf(instance));
}

/// Whether nothing follows `at` in `root`'s tree order: no next sibling on
/// the way back up to `root`.
fn isLastInTree(at: *NodeBase, root: *NodeBase) bool {
    var node = at;
    while (node != root) : (node = node.parent_node orelse return true) {
        if (node.next_sibling != null) return false;
    }
    return true;
}

/// What `node` holds of its Browser's DOM memory, as far as its NodeBase and
/// its Instance say without a call into its type: its slab slot and state
/// block (instance_bridge.storageBytes, what its registration counted), the
/// blocks of their own its node-level rare fields hold (the node name's
/// record), its registered observer
/// records (NodeBase's own counts) and - a leaf, which is a CharacterData
/// node - its data's block (character_data.Data.countedBytes, what
/// CharacterData counted for it: lane vm1). NOT summed: the node's sparse rare block
/// itself (dom.node_rare_data: an element's fields share it since lane
/// nm2, and an element's rare block was never summed) and what the node's
/// type counts beside them - an element's rare fields' own blocks, a Document's rare data, a
/// state block an InstanceRegistry made - and what a node owns outside its
/// child list (a host's shadow tree, a template's contents). Those stay in
/// the figure until the node is freed: the sum is a floor, never more than
/// the tree's frees take out (pinned in tests/html/dm2_dying_figure_test.zig).
/// Only for a node not released (its storage left the figure then).
inline fn countedBytes(node: *const NodeBase, instance: *const runtime.Instance) usize {
    // A plain type's is a constant of the type, which keeps nothing beside its node.
    var bytes = if (plain_teardown.Plain.of(instance)) |plain| plain.storage_bytes else instance_bridge.storageBytes(instance) + bytesBeside(instance);
    if (node.child_facts.leaf) bytes += character_data.Data.ofLeaf(node).countedBytes();
    if (!node.rare.isEmpty()) {
        bytes += node_rare_data.nodeFieldsOwnBytes(node.rare);
        var observers = node.registeredObservers();
        while (observers.next()) |_| bytes += @sizeOf(node_base.ObserverRegistration);
    }
    return bytes;
}

/// What the kind of `instance` says that it keeps beside its node and that
/// goes with it (dom.node_steps `BytesBeside`): megabytes for an img whose
/// picture was decoded, which the engine would else believe alive.
fn bytesBeside(instance: *const runtime.Instance) usize {
    const steps = node_steps.ofInstance(instance) orelse return 0;
    return (steps.bytes_beside orelse return 0)(instance);
}

/// Take `child`, `parent`'s last child, out of its sibling links (a node's
/// children: NodeBase.children).
fn unlinkLastChild(parent: *NodeBase, child: *NodeBase) void {
    parent.unlinkChild(child);
    // The pointer and the parent bit only: a dying tree's holds stay on its
    // root, which its own free takes out of its document (refcount.nodeFreed).
    refcount.unlinkForTeardown(child);
}

fn positionOf(node: *NodeBase) Position {
    const raw = instance_bridge.getInstance(node) orelse return .{};
    const instance: *runtime.Instance = @ptrCast(@alignCast(raw));
    return .{ .instance = instance, .generation = SlabAllocator.generationOf(instance) };
}

/// The node to resume from: the saved one while it is the same object and
/// still in `root`'s tree, else the root (script may have run since).
fn resumePoint(root: *NodeBase, position: Position) *NodeBase {
    const instance = position.instance orelse return root;
    if (SlabAllocator.generationOf(instance) != position.generation) return root;
    const node = instance_bridge.getNodeBase(instance) orelse return root;
    var up: ?*NodeBase = node;
    while (up) |n| : (up = refcount.hostIncludingParent(n)) {
        if (n == root) return node;
    }
    return root;
}
