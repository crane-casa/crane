//! Node holds: native references to nodes that keep them alive without a
//! wrapper per node, for any holder - a MutationRecord, a static NodeList, a
//! live collection's root, a queued task.
//!
//! Every hold is a COUNTED reference on its node (`refcount.holderRef`;
//! refcount step 5): WebKit's holders keep a `Ref<Node>` (ChildListRecord,
//! StaticNodeList, RangeBoundaryPoint), and since refcount step 7 the counts
//! decide every free - a held node is never freed under its hold during its
//! realm's life. A held node keeps its whole tree, so one reference does for
//! many nodes of a tree while they are in it: `ListNodes`, the one holder that
//! counts on that, and `TreeLists`, which says who tells it when that ends.
//!
//! What a holder holds FOR SCRIPT - a node script can read back from it - it
//! also names to the engine's collector, so the holder's wrapper keeps the
//! held nodes' wrappers and their trees' (the wrapper redesign's P6,
//! tmp/redesign/wrapper-redesign-design.md 3.2 rule (d) and 4.4
//! "Holders"; refcount step 9b): the holder's type declares `pub fn
//! traceHeldNodes(instance, tracer)` on its InternalState
//! (runtime.lifetime.heldNodesOf puts it in its VTable), which calls `trace`
//! on its holds, and `trace` asks the walk (dom.wrapper_tracing.traceHeld)
//! for each node: its own wrapper and every wrapper of its host-including
//! tree and its node document's tree. It runs in the collector's atomic
//! pause, so it only reads. No wrapper is made for a held node - the cost
//! lesson docs/lessons/architecture-tracing-a-holders-nodes-makes-a-
//! wrapper-per-node.md: the trace names the wrappers that exist. Blink's
//! holders trace their `Member<Node>`s the same way (Chromium 131.0.6778.0:
//! StaticNodeTypeList::Trace `nodes_`, ChildListRecord::Trace `target_` and
//! siblings, IntersectionObserverEntry::Trace `target_`, XPathResult::Trace
//! `node_set_` and `document_`, HTMLConstructionSite::Trace `open_elements_`,
//! `active_formatting_elements_`, `head_` and `form_`).
//!
//! Until the redesign's P7 the V8 adapter also keeps the holders' JS edges
//! (engine.keepOpaqueRoot, called only while the engine's wrapper tracing
//! is `.emulated`): `MemberHold` draws one. The node holds' chain on each
//! node (`NodeBase.holds`), its rescues of detached roots, the scanning
//! holders' registry and the removing-steps callback that asked them are
//! gone with P6 - tracing finds a held node wherever its tree went.
//!
//! A node freed under its hold - only the Browser's final sweep frees a node
//! whatever the counts say (since refcount step 7b a realm's end frees none:
//! dom.refcount's header) - is recognised the way the wrapper's own
//! reference recognises one:
//! its slab slot freed or reissued (the generation), or its teardown begun
//! (`instance_lifecycle.isCleanupStarted`: Node.deinit, and the final
//! sweep's release of the NodeBase, mark it). Its reference is then
//! FORGOTTEN, never released. The slab outlives every node of its Browser,
//! so the check reads nothing freed; a hold must not outlive its node's
//! Browser.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
pub const Answer = @import("selector").answer.Answer;
pub const Shared = @import("selector").answer.Shared;
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.node_holds);
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const element_tasks = @import("element_tasks.zig");
const engine = @import("engine");
const NodeBase = @import("node_base.zig").NodeBase;
const instance_bridge = @import("instance_bridge.zig");
const template_contents = @import("template_contents.zig");
const refcount = @import("refcount.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");
const wrapper_tracing = @import("wrapper_tracing.zig");

/// Whether `node` is still the node taken at `generation`: its slot not
/// freed or reissued, and its teardown not begun - the Browser's final sweep
/// can release a node's NodeBase while its slab slot, and its generation,
/// stay live, and a realm's teardown can run a node's destructor before its
/// storage goes (gc_integration.releaseOwned). The one liveness test for a
/// native link to a node: a counted hold (`Hold`) and a weak one
/// (dom.lazy_load_observer's targets, a same_object.Link) both read it
/// before they read anything of the node ([ruling lazy635-9]).
pub inline fn nodeStillLive(node: *runtime.Instance, generation: u64) bool {
    return runtime.instance_lifecycle.isStillLive(node, generation);
}

/// One hold on one node: one counted reference on it (`refcount.holderRef`)
/// for as long as it holds it. Two words, since a result list has one for each
/// of its nodes: the node's tree node is found from the node (`treeNodeOf`),
/// once it is known to stand. No link: it may move while it holds - only
/// its holder names it.
pub const Hold = extern struct {
    /// The held node; null when this hold holds nothing (released, or a null
    /// member such as a record's absent sibling).
    node: ?*runtime.Instance = null,
    /// The node's slab generation when it was held.
    generation: u64 = 0,

    /// The held node, or null when it was freed outside the collector - a
    /// teardown net, never the behaviour: the hold is what keeps it.
    pub fn get(self: *const Hold) ?*runtime.Instance {
        const node = self.node orelse return null;
        if (!stillHeld(node, self.generation)) return null;
        return node;
    }

    /// Whether `node` is still the node held at `generation`
    /// (`nodeStillLive`).
    fn stillHeld(node: *runtime.Instance, generation: u64) bool {
        return nodeStillLive(node, generation);
    }

    /// The tree node of a held node that stands (`stillHeld`): it is read
    /// from the node's own state, which goes with it.
    inline fn treeNodeOf(node: *runtime.Instance) *NodeBase {
        return @import("node_base.zig").ofState(node.state);
    }

    fn link(self: *Hold, node: *runtime.Instance, base: *NodeBase) void {
        if (builtin.mode == .debug) invariant.assert(base == treeNodeOf(node), @src());
        self.* = .{
            .node = node,
            .generation = runtime.SlabAllocator.generationOf(node),
        };
        refcount.holderRef(base);
    }

    fn unlink(self: *Hold) void {
        const node = self.node orelse return;
        self.node = null;
        // A node freed under it took its reference with it: forgotten.
        if (!stillHeld(node, self.generation)) return;
        refcount.holderDeref(treeNodeOf(node));
    }

    /// `unlink` by the holder's plain end (`RefHold.leave`).
    inline fn leave(self: *Hold, queue: ?*runtime.gc.DeferredTeardown) void {
        const node = self.node orelse return;
        self.node = null;
        if (!stillHeld(node, self.generation)) return;
        refcount.holderLeaves(treeNodeOf(node), node, self.generation, queue);
    }

    /// The collector's pause (a holder's `traceHeldNodes`): the held node's
    /// wrapper and every wrapper of its trees are kept (design 3.2 (d)).
    /// Reads only.
    pub fn trace(self: *const Hold, tracer: *engine.Tracer) void {
        wrapper_tracing.traceHeld(treeNodeOf(self.get() orelse return), tracer);
    }
};

/// Whether the engine keeps node tracing's edges, so that a holder draws one
/// beside its hold (`keepMemberOf`).
const keeps_node_edges = engine.capabilities.wrapper_tracing == .emulated;

/// `owner`'s wrapper keeps `member` while the engine keeps node tracing's
/// edges (`.emulated` wrapper tracing: V8 until the redesign's P7; the
/// JavaScriptCore public-API path, design 5.2): engine.keepOpaqueRoot, an
/// edge to `member`'s own wrapper, else to its tree's wrapped root. Makes no
/// wrapper - the holder's trace keeps what an edge cannot reach (P6 deleted
/// the wrap-first net). A member that is not a node is kept as
/// engine.traceChild keeps it, whatever the engine. Whether a keep was
/// taken (the slot may hold an edge to forget).
fn keepMemberOf(owner: *runtime.Instance, member: *runtime.Instance, is_node: bool, slot: engine.TracedSlot) bool {
    if (!owner.ctx.hasEngine() or !member.ctx.hasEngine()) return false;
    if (is_node and !keeps_node_edges) return false;
    // traced-edges: leak-shape: a member that is not a node is named with its slab generation (MemberHold.get answers null once it is freed), and a node member is held and walked, so a lost edge never reads a freed member
    engine.keepOpaqueRoot(owner, member, slot);
    return true;
}

/// One node a holder holds and keeps for script: a live collection's root
/// (refcount design 5h; WebKit's collections hold `Ref<ContainerNode>
/// m_ownerNode`), an entry's target, a saved focus. A counted hold, traced
/// by its owner's `traceHeldNodes` (`trace`), plus - while the engine keeps
/// node edges - the owner's keep of the member's opaque root. A member that
/// is not a node (a collection that roots a RadioNodeList) is kept, not
/// counted.
pub const MemberHold = struct {
    hold: Hold = .{},
    /// The member when it is not a node (kept, not counted), with its
    /// generation; a node member is the hold's.
    other: ?*runtime.Instance = null,
    other_generation: u64 = 0,
    kept: bool = false,

    /// Hold `member` from `owner` and keep its opaque root in `slot`. The
    /// member hold holds nothing yet.
    pub fn take(self: *MemberHold, owner: *runtime.Instance, member: *runtime.Instance, slot: engine.TracedSlot) void {
        invariant.assert(self.hold.node == null and self.other == null, @src());
        const base = instance_bridge.getNodeBase(@ptrCast(member));
        if (base) |node| {
            self.hold.link(member, node);
        } else {
            self.other = member;
            self.other_generation = runtime.SlabAllocator.generationOf(member);
        }
        self.kept = keepMemberOf(owner, member, base != null, slot);
    }

    /// The member's tree node while it is alive and a node; null otherwise.
    pub fn liveBase(self: *const MemberHold) ?*NodeBase {
        return Hold.treeNodeOf(self.hold.get() orelse return null);
    }

    /// The member, or null once it was freed (a teardown net).
    pub fn get(self: *const MemberHold) ?*runtime.Instance {
        if (self.other) |member| {
            if (runtime.SlabAllocator.generationOf(member) != self.other_generation) return null;
            return member;
        }
        return self.hold.get();
    }

    /// Let the member go, and the keep: the owner is cleared or going.
    pub fn release(self: *MemberHold, owner: *runtime.Instance, slot: engine.TracedSlot) void {
        self.hold.unlink();
        self.other = null;
        if (self.kept) engine.forgetTracedChild(owner, slot);
        self.kept = false;
    }

    /// The collector's pause: the member node's wrappers (`Hold.trace`). A
    /// member that is not a node is kept by its edge.
    pub fn trace(self: *const MemberHold, tracer: *engine.Tracer) void {
        self.hold.trace(tracer);
    }
};

/// A `MemberHold` whose member is always a node: 16 bytes on an engine that
/// traces held nodes itself, against a MemberHold's 40, for a holder script makes in
/// numbers - every getComputedStyle's declaration names its element with one
/// (GitHub #598), as Blink's CSSComputedStyleDeclaration does with its
/// `Member<Element> element_` - and for a member that changes often: a
/// TreeWalker's current node, a NodeIterator's reference (GitHub #785).
/// The same counted reference, the same trace, and - while the engine keeps
/// node edges - the same keep.
pub const NodeMemberHold = struct {
    hold: Hold = .{},
    /// Whether a keep was taken (`keepMemberOf`): never on an engine that
    /// traces held nodes itself.
    kept: if (keeps_node_edges) bool else void = if (keeps_node_edges) false else {},

    /// Hold `member`, a node, from `owner`, and keep its opaque root in
    /// `slot`. Holds nothing yet.
    pub fn take(self: *NodeMemberHold, owner: *runtime.Instance, member: *runtime.Instance, slot: engine.TracedSlot) void {
        invariant.assert(self.hold.node == null, @src());
        const base = instance_bridge.getNodeBase(@ptrCast(member)) orelse invariant.fail(@src(), "a NodeMemberHold's member is a node");
        self.hold.link(member, base);
        if (keeps_node_edges) self.kept = keepMemberOf(owner, member, true, slot);
    }

    /// Hold `member`, a node, from now on - or nothing, for null - and let go
    /// of what this held. The new one first: the two may be in one tree that
    /// nothing else holds, and a tree with no hold at all is garbage. Holding
    /// the node it holds already changes nothing.
    pub fn set(self: *NodeMemberHold, owner: *runtime.Instance, member: ?*runtime.Instance, slot: engine.TracedSlot) void {
        const node = member orelse return self.release(owner, slot);
        if (self.hold.node == node and Hold.stillHeld(node, self.hold.generation)) return;
        var before = self.hold;
        self.hold = .{};
        self.take(owner, node, slot);
        before.unlink();
    }

    /// `take` for a caller that has the node itself.
    pub inline fn takeNode(self: *NodeMemberHold, owner: *runtime.Instance, node: *NodeBase, slot: engine.TracedSlot) void {
        invariant.assert(self.hold.node == null, @src());
        const member = node.instance();
        self.hold.link(member, node);
        if (keeps_node_edges) self.kept = keepMemberOf(owner, member, true, slot);
    }

    /// `set` for a step that frees nothing and asks the engine nothing (a
    /// direct member): hold `node` in place of what this holds. False, with
    /// nothing done, where the node this holds would go with it, and on an
    /// engine that keeps node edges.
    pub inline fn moveTo(self: *NodeMemberHold, node: *NodeBase) bool {
        if (keeps_node_edges) return false;
        const before = self.treeNode() orelse return false;
        if (before == node) return true;
        if (!refcount.isHeldBesides(before)) return false;
        const next = node.registeredInstance() orelse return false;
        self.hold.link(next, node);
        refcount.holderDerefBesides(before, 1);
        return true;
    }

    /// The member's tree node while it stands; null otherwise.
    pub inline fn treeNode(self: *const NodeMemberHold) ?*NodeBase {
        return Hold.treeNodeOf(self.hold.get() orelse return null);
    }

    /// Whether an owner that holds nodes and nothing else has nothing to end but its holds (`letGo`; runtime.VTable.ends_plainly): on an
    /// engine that keeps node edges each hold has one to forget.
    pub const may_end_plainly = !keeps_node_edges;

    /// Whether all of `holds`, one owner's, go with nothing freed or queued: each node is held by more than these.
    pub fn endPlainly(holds: []const *const NodeMemberHold) bool {
        if (keeps_node_edges) return false;
        for (holds, 0..) |held, i| {
            if (held.hold.node == null) continue;
            const node = held.treeNode() orelse return false;
            // An owner may hold one node twice: a new walker stands at its root.
            var ends: u32 = 1;
            for (holds[0..i]) |before| ends += @intFromBool(before.hold.node == held.hold.node);
            if (!refcount.isHeldBesidesBy(node, ends)) return false;
        }
        return true;
    }

    /// The hold ends with its owner, which has nothing else to end (`may_end_plainly`). Where nothing else holds the node, `queue` ends
    /// the reference with the others of the run; without one, what it leaves with no hold waits in the agent's queue, as after `release`.
    pub inline fn letGo(self: *NodeMemberHold, queue: ?*runtime.gc.DeferredTeardown) void {
        self.hold.leave(queue);
    }

    // TWO HOLDS OF ONE OWNER ON ONE NODE, taken, moved and let go of at once: a new walker stands at its root and a new iterator's
    // reference is its root, a new range starts and ends in its document, and one that selects a node, or what is in a node, starts
    // and ends in one node before and after.

    /// `takeNode` of both, for an object that has just been made.
    pub inline fn takeBoth(self: *NodeMemberHold, other: *NodeMemberHold, owner: *runtime.Instance, node: *NodeBase, slot: engine.TracedSlot, other_slot: engine.TracedSlot) void {
        if (keeps_node_edges) {
            self.takeNode(owner, node, slot);
            return other.takeNode(owner, node, other_slot);
        }
        invariant.assert(self.hold.node == null and other.hold.node == null, @src());
        const member = node.instance();
        const hold: Hold = .{ .node = member, .generation = runtime.SlabAllocator.generationOf(member) };
        refcount.holderRefs(node, 2);
        self.hold = hold;
        other.hold = hold;
    }

    /// Whether both hold the same node, or neither one.
    inline fn holdsSame(self: *const NodeMemberHold, other: *const NodeMemberHold) bool {
        return self.hold.node == other.hold.node and self.hold.generation == other.hold.generation;
    }

    /// `moveTo` of both, which hold the same node (`holdsSame`).
    pub inline fn moveBothTo(self: *NodeMemberHold, other: *NodeMemberHold, node: *NodeBase) bool {
        if (keeps_node_edges or !self.holdsSame(other)) return false;
        const before = self.treeNode() orelse return false;
        if (before == node) return true;
        if (!refcount.isHeldBesidesBy(before, 2)) return false;
        const next = node.registeredInstance() orelse return false;
        const hold: Hold = .{ .node = next, .generation = runtime.SlabAllocator.generationOf(next) };
        refcount.holderRefs(node, 2);
        self.hold = hold;
        other.hold = hold;
        refcount.holderDerefBesides(before, 2);
        return true;
    }

    /// `letGo` of both.
    pub inline fn letBothGo(self: *NodeMemberHold, other: *NodeMemberHold, queue: ?*runtime.gc.DeferredTeardown) void {
        if (self.holdsSame(other)) if (self.treeNode()) |node| if (refcount.isHeldBesidesBy(node, 2)) {
            self.hold.node = null;
            other.hold.node = null;
            return refcount.holderDerefBesides(node, 2);
        };
        self.letEachGo(other, queue);
    }

    /// Out of line: the end of nearly every walker, iterator and range is the one above.
    noinline fn letEachGo(self: *NodeMemberHold, other: *NodeMemberHold, queue: ?*runtime.gc.DeferredTeardown) void {
        self.letGo(queue);
        other.letGo(queue);
    }

    /// `take` for an owner native code may have made, which script has not
    /// seen yet - an event it will fire: the collector asks an owner with no
    /// wrapper too, until it has one (engine.noteUnwrappedTracedOwner), so
    /// that what the page put on the member's wrapper is there when script
    /// hears of it. Out of memory, the member is held all the same: only its
    /// wrapper may be made anew. Ended by `releaseNoted`.
    pub fn takeNoted(self: *NodeMemberHold, owner: *runtime.Instance, member: *runtime.Instance, slot: engine.TracedSlot) void {
        self.take(owner, member, slot);
        engine.noteUnwrappedTracedOwner(owner) catch {};
    }

    /// `release` at the owner's end, and the end of its note.
    pub fn releaseNoted(self: *NodeMemberHold, owner: *runtime.Instance, slot: engine.TracedSlot) void {
        if (self.hold.node == null) return;
        engine.forgetUnwrappedTracedOwner(owner);
        self.release(owner, slot);
    }

    /// The member, or null once it was freed (a teardown net).
    pub fn get(self: *const NodeMemberHold) ?*runtime.Instance {
        return self.hold.get();
    }

    /// Let the member go, and the keep: the owner is cleared or going.
    pub fn release(self: *NodeMemberHold, owner: *runtime.Instance, slot: engine.TracedSlot) void {
        self.hold.unlink();
        if (keeps_node_edges) {
            if (self.kept) engine.forgetTracedChild(owner, slot);
            self.kept = false;
        }
    }

    /// The collector's pause: the member node's wrappers (`Hold.trace`).
    pub fn trace(self: *const NodeMemberHold, tracer: *engine.Tracer) void {
        self.hold.trace(tracer);
    }
};

// ============================================================================
// Counted references: a holder's Ref(Node)
// ============================================================================

/// One node a holder names, held by one counted reference and nothing more:
/// the refcount design's `Ref(T)` / `?Ref(T)` (section 1.6). A holder whose
/// member may be no node (an event's target) keeps such a member some other
/// way, an edge from its wrapper (engine.traceChild), and a node for script
/// by its `traceHeldNodes` (`trace`; `keepsForScript` says which). A holder
/// the node itself keeps draws an edge still (GitHub #785, src/AGENTS.md "DOM
/// lifetime"). WebKit's holders keep these as plain members:
/// RangeBoundaryPoint `Ref<Node> m_container`
/// (Source/WebCore/dom/RangeBoundaryPoint.h), NodeIteratorBase `const
/// Ref<Node> m_root` (dom/Traversal.h), TreeWalker `Ref<Node> m_current`
/// (dom/TreeWalker.h), Event `RefPtr<EventTarget> m_target` (dom/Event.h),
/// EventContext `RefPtr<Node> m_node` (dom/EventContext.h).
///
/// A `Hold`: one `refcount.holderRef` while it holds the node. A node freed
/// under it - the Browser's final sweep - is FORGOTTEN, never
/// released (`Hold.stillHeld`), so a later `set` or `release` writes nothing
/// to the freed node. A member that is not a node (a Window, an
/// XMLHttpRequest) is not counted - decision D3, nodes first - and this
/// holds nothing for it.
///
/// Let go once, at the holder's end (`release` on one never taken, or
/// again, does nothing).
pub const RefHold = struct {
    hold: Hold = .{},

    /// Hold `member` - or nothing, for null - and let go of what this held.
    /// Holding the node it holds already changes nothing.
    pub fn set(self: *RefHold, member: ?*runtime.Instance) void {
        const target = member orelse return self.hold.unlink();
        if (self.holds(target)) return;
        self.hold.unlink();
        const base = instance_bridge.getNodeBase(@ptrCast(target)) orelse return;
        self.hold.link(target, base);
    }

    /// `set` for a caller that has `member`'s tree node already: `base`, or
    /// null when `member` is not a node.
    pub fn setNode(self: *RefHold, member: *runtime.Instance, base: ?*NodeBase) void {
        if (self.holds(member)) return;
        self.hold.unlink();
        self.hold.link(member, base orelse return);
    }

    /// Hold the node `base` is the tree node of, from holding nothing. A node
    /// with no platform object - built below the WebIDL layer - is one script
    /// cannot see: nothing is held for it.
    pub fn takeNode(self: *RefHold, base: *NodeBase) void {
        invariant.assert(self.hold.node == null, @src());
        self.hold.link(base.registeredInstance() orelse return, base);
    }

    /// The node, or null when this holds none or it was freed (`Hold.get`).
    pub fn get(self: *const RefHold) ?*runtime.Instance {
        return self.hold.get();
    }

    /// Whether this holds `member` now: taken on it, at the slab generation
    /// it was held at.
    pub fn holds(self: *const RefHold, member: *runtime.Instance) bool {
        return self.hold.node == member and Hold.stillHeld(member, self.hold.generation);
    }

    /// Whether the node this holds is kept for script by the holder's
    /// `traceHeldNodes` alone (`trace`): false while it holds none - a member
    /// that is no node - and on an engine whose holders draw an edge.
    pub fn keepsForScript(self: *const RefHold) bool {
        return !keeps_node_edges and self.hold.node != null;
    }

    /// The collector's pause (a holder's `traceHeldNodes`): `Hold.trace`.
    pub fn trace(self: *const RefHold, tracer: *engine.Tracer) void {
        self.hold.trace(tracer);
    }

    /// Let the node go. Safe on a hold never taken, and to repeat.
    pub fn release(self: *RefHold) void {
        self.hold.unlink();
    }

    /// `release` by the plain end of the object this is a part of
    /// (runtime.VTable.ends_plainly, a level's `letGo`): the last reference to
    /// a node is `queue`'s to end with the others of the run.
    pub inline fn leave(self: *RefHold, queue: ?*runtime.gc.DeferredTeardown) void {
        if (self.hold.node != null) self.leaveNode(queue);
    }

    /// Out of line: most events were dispatched at no node, and the end of each of those made room for this.
    noinline fn leaveNode(self: *RefHold, queue: ?*runtime.gc.DeferredTeardown) void {
        self.hold.leave(queue);
    }
};

/// A counted reference for a holder that has the node's tree node at hand
/// and lives a short, bounded time - the items of an event's path while
/// dispatch runs: WebKit's EventContext `RefPtr<Node> m_node`. A node freed
/// under it is recognised the way the wrapper's own reference recognises one
/// (wrapper_cache `releaseCounted`): its slot reissued, or its teardown
/// begun - and then it is forgotten, never released. 16 bytes. Counted
/// only: since step 7 the count keeps the node (tests/v8/
/// wr1_counted_hold_test.zig), and the guards in `release` answer for the
/// free made whatever the counts say (dom.refcount's header).
pub const CountedRef = struct {
    /// The node held, or null for none.
    base: ?*NodeBase = null,
    /// The slab generation of the instance behind `base` when it was taken.
    generation: u64 = 0,

    /// Take one reference on `base`, the tree node of `instance` (nothing
    /// for null: not a node). The ref holds nothing before.
    pub fn take(self: *CountedRef, instance: *runtime.Instance, base: ?*NodeBase) void {
        invariant.assert(self.base == null, @src());
        const node = base orelse return;
        self.* = .{ .base = node, .generation = runtime.SlabAllocator.generationOf(instance) };
        refcount.holderRef(node);
    }

    /// Let it go - `instance` is the one it was taken for - unless the node
    /// went first (then it is forgotten). Safe on a ref holding nothing.
    pub fn release(self: *CountedRef, instance: *runtime.Instance) void {
        const node = self.base orelse return;
        self.base = null;
        if (runtime.SlabAllocator.generationOf(instance) != self.generation) return;
        if (runtime.instance_lifecycle.isCleanupStarted(instance)) return;
        refcount.holderDeref(node);
    }
};

/// A document that is kept while steps run that a script may end it in, and its wrapper,
/// which the page may have put something on. In a realm that waits for the engine (GitHub
/// #1981) there is none, and one that comes meanwhile is kept with it.
pub const StepsHold = struct {
    hold: ReachableHold = .{},

    pub fn take(document: *runtime.Instance) StepsHold {
        var self: StepsHold = .{};
        if (instance_bridge.getNodeBase(document)) |base| self.hold.take(document, base);
        return self;
    }

    pub fn release(self: StepsHold) void {
        var hold = self.hold;
        hold.release();
    }
};

// ============================================================================
// Task holds: what a queued native task keeps
// ============================================================================

/// One platform object a queued native task - a record with no wrapper and no
/// Instance owner - keeps until the task ends: refcount design 2.4's
/// `GCReachableRef`, in shadow mode. WebKit's `Node::queueTaskKeepingNodeAlive`
/// captures `GCReachableRef(node)` (Source/WebCore/dom/NodeInlines.h): a
/// counted reference plus a keep of the node's wrapper, which
/// `JSNodeOwner::isReachableFromOpaqueRoots` reads (GCReachableRefMap); Blink
/// posts such a task with `WrapPersistent(element)`
/// (HTMLElement::QueuePopoverToggleEvent).
///
/// A node is held twice over: a counted hold (`Hold`) and ONE counted
/// pending-activity keep of its wrapper (`engine.keepPlatformObjectAlive`).
/// A node with no wrapper is wrapped first, so the keep has a wrapper to
/// keep - in a detached realm too, where a kept wrapper hangs from the
/// realm's global object. (Since the redesign's P5 the agent's keeps also
/// walk a kept node's tree whether or not it is wrapped, rule 3.2 (c); the
/// net stays until the keeps need no wrapper in a detached realm either.)
/// A member that is not a node (a CloseWatcher) is kept, not counted.
///
/// Its ends are its owner's: `take` when the task is queued, `release`
/// exactly once when it ends - after its steps when it runs, or when it is
/// cancelled or dropped. It is not a raw pointer plus a generation: the hold
/// KEEPS its member; the generation only answers for a free the collector
/// does not make (the member's realm's end), as `Hold.get` does.
/// Whether `member`'s Browser made an isolated world (its realms' objects
/// may then have a wrapper per world).
fn worldsActive(member: *runtime.Instance) bool {
    const scope = member.ctx.browserScope() orelse return false;
    return scope.isolated_worlds_active.load(.monotonic);
}

pub const TaskHold = struct {
    hold: Hold = .{},
    /// The member when it is not a node, with its generation.
    other: ?*runtime.Instance = null,
    other_generation: u64 = 0,
    /// Whether this hold took a pending-activity keep.
    kept: bool = false,
    state: enum(u8) { empty, held, released } = .empty,

    /// Hold `member` (a node, or any platform object) until `release`.
    pub fn take(self: *TaskHold, member: *runtime.Instance) void {
        invariant.assert(self.state != .held, @src());
        if (instance_bridge.getNodeBase(@ptrCast(member))) |base| {
            self.hold.link(member, base);
        } else {
            self.other = member;
            self.other_generation = runtime.SlabAllocator.generationOf(member);
        }
        self.state = .held;
        if (!member.ctx.hasEngine()) return;
        // The shadow-mode net: a node held by a keep must have a wrapper
        // for the keep to keep anything. Made in its relevant realm, then
        // kept, then the temporary hold let go. The keep keeps that realm's
        // wrapper (whose walk keeps the node's isolated-world wrappers,
        // protocol_worlds.traceWorldWrappers): once its Browser made a world,
        // a wrapper only a world made - which engine.hasWrapper counts, as
        // it counts every world's - is not one, so the realm's own is asked
        // for (retainValue answers it when it exists).
        // (In a realm that waits for the engine there is no wrapper, and no page that put
        // something on one: the keep alone is there when it gets one.)
        const own_wrapper_known = self.other != null or member.ctx.waitsForEngine() or (engine.hasWrapper(member) and !worldsActive(member));
        const made: ?engine.Owned = if (!own_wrapper_known)
            engine.retainValue(member.ctx, .{ .instance = member }) catch null
        else
            null;
        defer if (made) |wrapper| wrapper.release();
        // A node whose wrapper could not be made (out of memory) takes no
        // keep: `keepPlatformObjectAlive` cannot say it failed, and on an
        // unwrapped member it records the keep in its realm's side table,
        // which out of memory records nothing - a release would then end a
        // keep nobody took, or another owner's (row 130 review F2;
        // docs/lessons/architecture-a-counted-keep-the-engine-may-not-record-must-not-be-released.md).
        // Its counted hold still keeps it. A member that is not a node keeps
        // the side-table keep a wrapper made later takes (a CloseWatcher is
        // held from its constructor, before the binding wraps it).
        if (!own_wrapper_known and made == null) return;
        // A keep the engine could not record is not taken (lane traceerr1):
        // `kept` stays false, and the counted hold still keeps the member.
        engine.keepPlatformObjectAliveChecked(member) catch return;
        self.kept = true;
    }

    /// The member, or null once it was freed outside the collector (its
    /// realm's end) - a teardown net, never the behaviour: the hold is what
    /// keeps it.
    pub fn get(self: *const TaskHold) ?*runtime.Instance {
        if (self.other) |member| {
            if (runtime.SlabAllocator.generationOf(member) != self.other_generation) return null;
            return member;
        }
        return self.hold.get();
    }

    /// Whether this hold holds a member now.
    pub fn isHeld(self: *const TaskHold) bool {
        return self.state == .held;
    }

    /// Let the member go: exactly once, at its owner's end. The keep ends
    /// first, while the member is live - one freed at its realm's end took
    /// its keep with its wrapper cache, so it is never released then - and
    /// the counted hold after it. A hold never taken ends nothing.
    pub fn release(self: *TaskHold) void {
        switch (self.state) {
            .empty => return,
            .released => {
                if (builtin.mode == .debug) std.debug.panic("node_holds.TaskHold {*} released twice", .{self});
                log.err("node_holds.TaskHold {*} released twice", .{self});
                return;
            },
            .held => {},
        }
        if (self.kept) if (self.get()) |member| engine.releasePlatformObject(member);
        self.kept = false;
        self.hold.unlink();
        self.other = null;
        self.state = .released;
    }
};

/// One node a holder will hand to script later, kept for it: refcount design
/// 2.4's `GCReachableRef`, for a holder no collector asks - a script element
/// whose script waits (html/script_execution.zig). Unlike `TaskHold`, it never
/// wraps: wrapping a node for a holder is the cost lane edges measured (2.55x
/// on an observed parse; docs/lessons/architecture-tracing-a-holders-nodes-
/// makes-a-wrapper-per-node.md). A holder the collector does ask names its
/// nodes in `traceHeldNodes` instead: a MutationObserver's pending targets were
/// held so until its waiting records named them (GitHub #662).
///
/// WebKit's GCReachableRef (Source/WebCore/dom/GCReachableRef.h) is a RefPtr
/// plus an entry in GCReachableRefMap, a HashCountedSet that
/// JSNodeOwner::isReachableFromOpaqueRoots reads to keep a disconnected
/// node's wrapper (bindings/js/JSNodeCustom.cpp). Here: a counted hold
/// (`Hold`) and ONE counted pending-activity keep of the node
/// (engine.keepPlatformObjectAlive): the agent's keeps walk the kept node's
/// tree whether or not it is wrapped (rule 3.2 (c)), and a wrapper made
/// later is kept with it - so its expandos last until the holder lets go, as
/// WebKit's GC-time read of the map does.
///
/// A node freed under it - its realm's coordinated teardown, the final sweep
/// - reads as gone (`Hold.stillHeld`): its keep went with the node, and its
/// `release` then makes no engine call. Released once; a release of a hold
/// that holds nothing does nothing.
pub const ReachableHold = struct {
    hold: Hold = .{},
    /// Whether this hold took a pending-activity keep.
    kept: bool = false,

    /// Hold `member` (a node: `base` is its tree node) and keep its wrapper.
    /// The hold holds nothing before.
    pub fn take(self: *ReachableHold, member: *runtime.Instance, base: *NodeBase) void {
        invariant.assert(self.hold.node == null and !self.kept, @src());
        self.hold.link(member, base);
        if (!member.ctx.hasEngine()) return;
        // A keep the engine could not record is not taken (lane traceerr1):
        // `kept` stays false, and the hold still holds the member.
        engine.keepPlatformObjectAliveChecked(member) catch return;
        self.kept = true;
    }

    /// The node, or null once it was freed under the hold (a teardown net,
    /// never the behaviour: the hold is what keeps it).
    pub fn get(self: *const ReachableHold) ?*runtime.Instance {
        return self.hold.get();
    }

    /// Whether this holds `member` now: taken on it at the slab generation
    /// it was held at.
    pub fn holds(self: *const ReachableHold, member: *runtime.Instance) bool {
        return self.hold.node == member and Hold.stillHeld(member, self.hold.generation);
    }

    /// Let the node go: the keep first, while the node is alive, then the
    /// counted hold.
    pub fn release(self: *ReachableHold) void {
        if (self.kept) if (self.hold.get()) |member| engine.releasePlatformObject(member);
        self.kept = false;
        self.hold.unlink();
    }
};

/// A Browser's queued element tasks (`ElementTask`): a supplement of its
/// scope (runtime.BrowserScope, docs/instances.md rule 2), reached through
/// the realm of the element a task targets. It is what HTML's toggle task
/// trackers read (`ElementTask.pending`), and its counts are the books a test
/// and the Browser's end check: every hold taken is released.
///
/// Element tasks are queued and run on the Browser's window agent thread,
/// with its DOM; nothing here is touched from another thread.
pub const ElementTasks = struct {
    allocator: Allocator,
    first: ?*Entry = null,
    /// Task holds taken and released by the tasks of this Browser.
    holds_taken: u64 = 0,
    holds_released: u64 = 0,
    /// Tasks queued, and tasks that ended (run, cancelled or dropped).
    queued: u64 = 0,
    ended: u64 = 0,

    /// A queued task's link: its Payload's name, and whether it was
    /// cancelled.
    pub const Entry = struct {
        kind: []const u8,
        prev: ?*Entry = null,
        next: ?*Entry = null,
    };

    pub fn init(allocator: Allocator) ElementTasks {
        return .{ .allocator = allocator };
    }

    /// The scope's end, after the Browser's loop dropped every task it still
    /// had: nothing may be left.
    pub fn deinit(self: *ElementTasks) void {
        if (self.first != null or self.holds_taken != self.holds_released) {
            log.err("{d} element task holds taken, {d} released, at the Browser's end", .{ self.holds_taken, self.holds_released });
        }
    }

    /// The tasks of the Browser `realm` belongs to, made on first use; null
    /// for a realm with no Browser scope (a test realm).
    pub fn of(realm: runtime.Context) ?*ElementTasks {
        const scope = realm.browser_scope orelse return null;
        return scope.of(ElementTasks) catch null;
    }

    /// The tasks of the Browser `realm` belongs to, if any were queued.
    pub fn existingOf(realm: runtime.Context) ?*ElementTasks {
        const scope = realm.browser_scope orelse return null;
        return scope.existing(ElementTasks);
    }

    fn link(self: *ElementTasks, entry: *Entry) void {
        entry.prev = null;
        entry.next = self.first;
        if (self.first) |head| head.prev = entry;
        self.first = entry;
    }

    fn unlink(self: *ElementTasks, entry: *Entry) void {
        if (entry.prev) |prev| prev.next = entry.next else self.first = entry.next;
        if (entry.next) |next| next.prev = entry.prev;
        entry.prev = null;
        entry.next = null;
    }
};

/// HTML "queue an element task" for a task that keeps the platform objects it
/// will hand to script until it ends (WebKit `Node::queueTaskKeepingNodeAlive`),
/// with both ends built in, so every hold is released exactly once.
///
/// `Payload` declares:
///   * `held_count`: how many members the task holds; member 0 is the
///     element the task is queued given;
///   * `fn steps(payload: *Payload, held: []const TaskHold) void`: the task's
///     steps, run as a task of the element's realm; `held[i].get()` reads a
///     member (null only after a teardown - the task then skips it);
///   * optionally `fn deinit(payload: *Payload) void`: what the payload owns;
///   * optionally `queued_given_relevant_global = true`: the task is a global
///     task given the ELEMENT's relevant global (runtime.global_tasks) - for
///     steps a spec or the browsers key on the element's own realm, not an
///     HTML element task. Each payload that sets it says why.
///
/// Otherwise the task is HTML's "queue an element task", queued by
/// dom.element_tasks.queueElementTask: a global task given the relevant
/// global of the element's node document ([ruling queuetask1-3]: Chrome and
/// Safari). Either global names the task's document.
///
/// The record goes when the task ends: when it runs (after its steps: the
/// running task is the holder while they run script), when it is cancelled
/// ("remove the task from its task queue": its holds end at once, and the
/// loop still frees the record), or when the loop drops it (a document that
/// can never be fully active again, the loop's end - which, for a Browser,
/// comes after its realms ended and before its scope does).
pub fn ElementTask(comptime Payload: type) type {
    return struct {
        const Self = @This();
        pub const held_count: usize = Payload.held_count;
        const kind: []const u8 = @typeName(Payload);
        // The task source "queue an element task on the X task source"
        // names, which every Payload states (`pub const task_source`).
        comptime {
            if (!@hasDecl(Payload, "task_source")) @compileError(@typeName(Payload) ++ " must declare its task source: pub const task_source: runtime.EventLoopTask.Source");
        }

        entry: ElementTasks.Entry = .{ .kind = kind },
        /// The books of the Browser it was queued in; null for a realm with
        /// no Browser scope.
        tasks: ?*ElementTasks = null,
        /// Whether `entry` is in `tasks`' list: until the task runs, is
        /// cancelled or ends.
        linked: bool = false,
        holds: [held_count]TaskHold = @as([held_count]TaskHold, @splat(.{})),
        payload: Payload,
        allocator: Allocator,
        cancelled: bool = false,

        /// Queue the task given `members[0]`, the element: an element task
        /// (dom.element_tasks), named by its node document's global. Whether it
        /// was queued: false when the realm has no loop or memory ran out -
        /// then nothing was taken and `payload` was deinitialized. A queued
        /// task may already have ended when this returns (a closing loop
        /// drops it at once), so the caller keeps no pointer to it: a
        /// tracker reads `pending`.
        pub fn queue(members: [held_count]?*runtime.Instance, payload: Payload) bool {
            var owned = payload;
            const element = members[0] orelse {
                deinitPayload(&owned);
                return false;
            };
            if (taskRealm(element).getOptionalEventLoop() == null) {
                log.warn("{s} not queued: the task's realm has no event loop", .{kind});
                deinitPayload(&owned);
                return false;
            }
            const allocator = element.ctx.allocator;
            const self = allocator.create(Self) catch {
                log.warn("{s} not queued: out of memory", .{kind});
                deinitPayload(&owned);
                return false;
            };
            self.* = .{ .payload = owned, .allocator = allocator };
            const tasks = ElementTasks.of(element.ctx);
            for (members, &self.holds) |member, *slot| {
                const value = member orelse continue;
                slot.take(value);
                if (tasks) |books| books.holds_taken += 1;
            }
            if (tasks) |books| {
                books.link(&self.entry);
                books.queued += 1;
                self.tasks = books;
                self.linked = true;
            }
            // The handoff: from here the loop owns the record, which may be
            // gone before queueElementTask returns.
            runtime.global_tasks.queueRealmGlobalTask(taskRealm(element), Payload.task_source, &run, self, &drop) catch drop(self);
            return true;
        }

        /// The realm whose global names the task: the element's own for a
        /// Payload queued given the element's relevant global, else its node
        /// document's (dom.element_tasks).
        fn taskRealm(element: *runtime.Instance) runtime.Context {
            const relevant_global = comptime @hasDecl(Payload, "queued_given_relevant_global") and Payload.queued_given_relevant_global;
            return if (relevant_global) element.ctx else element_tasks.nodeDocumentRealm(element);
        }

        /// The task of this kind queued given `element` that has neither run
        /// nor been cancelled: HTML's toggle task tracker for it.
        pub fn pending(element: *runtime.Instance) ?*Self {
            const tasks = ElementTasks.existingOf(element.ctx) orelse return null;
            var current = tasks.first;
            while (current) |entry| : (current = entry.next) {
                if (!std.mem.eql(u8, entry.kind, kind)) continue;
                const self: *Self = @fieldParentPtr("entry", entry);
                if (self.holds[0].get() == element) return self;
            }
            return null;
        }

        /// Each task of this kind still queued whose element is in `realm`:
        /// `f(context, payload, holds)` sees it, then it is cancelled (its
        /// holds go now; the loop's run or drop frees the record). For a
        /// document's teardown that must settle what its tasks carry while
        /// the realm still runs (html.fullscreen's unloading cleanup). `f`
        /// must queue no task of this kind.
        pub fn cancelEachIn(realm: runtime.Context, context: anytype, comptime f: fn (@TypeOf(context), *Payload, []const TaskHold) void) void {
            const tasks = ElementTasks.existingOf(realm) orelse return;
            var current = tasks.first;
            while (current) |entry| {
                current = entry.next;
                if (!std.mem.eql(u8, entry.kind, kind)) continue;
                const self: *Self = @fieldParentPtr("entry", entry);
                if (self.cancelled) continue;
                const element = self.holds[0].get() orelse continue;
                if (element.ctx != realm) continue;
                f(context, &self.payload, &self.holds);
                self.cancel();
            }
        }

        /// HTML "remove the task from its task queue": the task will not
        /// run, so what it holds goes now. The loop still has the record;
        /// its run or drop frees it.
        pub fn cancel(self: *Self) void {
            if (self.cancelled) return;
            self.cancelled = true;
            self.leaveList();
            self.releaseHolds();
        }

        /// The member at `index`, or null after a teardown.
        pub fn held(self: *const Self, index: usize) ?*runtime.Instance {
            return self.holds[index].get();
        }

        fn run(data: ?*anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(data orelse return));
            defer self.end();
            if (self.cancelled) return;
            // The tracker forgets the task before its steps run, so a
            // listener that queues another one starts from its own state
            // (WebKit ToggleEventTask::queue exchanges its data out before
            // dispatching: Source/WebCore/dom/ToggleEventTask.cpp).
            self.leaveList();
            const element = self.holds[0].get() orelse return;
            // A realm retired by a navigation runs nothing.
            if (!element.ctx.hasEngine()) return;
            engine.runTaskInRealm(element.ctx, steps, self) catch |err| {
                log.warn("{s} not run: {}", .{ kind, err });
            };
        }

        fn steps(data: ?*anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(data orelse return));
            Payload.steps(&self.payload, &self.holds);
        }

        fn drop(data: ?*anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(data orelse return));
            self.end();
        }

        fn leaveList(self: *Self) void {
            if (!self.linked) return;
            self.linked = false;
            self.tasks.?.unlink(&self.entry);
        }

        fn releaseHolds(self: *Self) void {
            for (&self.holds) |*slot| {
                if (!slot.isHeld()) continue;
                slot.release();
                if (self.tasks) |books| books.holds_released += 1;
            }
        }

        /// The task left the loop, run or not.
        fn end(self: *Self) void {
            self.leaveList();
            self.releaseHolds();
            if (self.tasks) |books| books.ended += 1;
            deinitPayload(&self.payload);
            self.allocator.destroy(self);
        }

        fn deinitPayload(payload: *Payload) void {
            if (comptime @hasDecl(Payload, "deinit")) payload.deinit();
        }
    };
}

/// A holder of many nodes, embedded in its owner's state: an XPathResult's
/// snapshot, the nodes a MutationRecord adds and removes past the first (a
/// static NodeList's: `ListNodes`). One counted hold per node, in the
/// holder's own order; its owner's `traceHeldNodes` calls `trace`.
pub const Holder = struct {
    /// What the holds are allocated with.
    allocator: Allocator,
    /// The holds, in the holder's own order; owned.
    holds: []Hold = &.{},

    pub fn init(allocator: Allocator) Holder {
        return .{ .allocator = allocator };
    }

    /// Hold `nodes`, in order (`T` is `*runtime.Instance`,
    /// `?*runtime.Instance` - a null holds nothing - or `*NodeBase`, the tree
    /// nodes themselves, which spares a lookup each). The holder holds
    /// nothing yet.
    pub fn hold(self: *Holder, comptime T: type, nodes: []const T) Allocator.Error!void {
        invariant.assert(self.holds.len == 0, @src());
        if (nodes.len == 0) return;
        const holds = try self.allocator.alloc(Hold, nodes.len);
        for (nodes, holds) |item, *slot| {
            slot.* = .{};
            const held = resolve(T, item) orelse continue;
            slot.link(held.node, held.base);
        }
        self.holds = holds;
    }

    /// `hold` for the tree nodes of `first` and then of `second`, one list of
    /// holds: a MutationRecord's added and removed nodes.
    pub fn holdBoth(self: *Holder, first: []const *NodeBase, second: []const *NodeBase) Allocator.Error!void {
        invariant.assert(self.holds.len == 0, @src());
        const count = first.len + second.len;
        if (count == 0) return;
        const holds = try self.allocator.alloc(Hold, count);
        for ([_][]const *NodeBase{ first, second }, [_][]Hold{ holds[0..first.len], holds[first.len..] }) |nodes, slots| {
            for (nodes, slots) |base, *slot| {
                slot.* = .{};
                if (base.registeredInstance()) |node| slot.link(node, base);
            }
        }
        self.holds = holds;
    }

    const Resolved = struct { node: *runtime.Instance, base: *NodeBase };

    /// A node to hold, as both its platform object and its tree node.
    fn resolve(comptime T: type, item: T) ?Resolved {
        switch (T) {
            *NodeBase => {
                const node: *runtime.Instance = @ptrCast(@alignCast(instance_bridge.getInstance(item) orelse return null));
                return .{ .node = node, .base = item };
            },
            *runtime.Instance => return .{ .node = item, .base = instance_bridge.getNodeBase(@ptrCast(item)) orelse return null },
            ?*runtime.Instance => {
                const node = item orelse return null;
                return .{ .node = node, .base = instance_bridge.getNodeBase(@ptrCast(node)) orelse return null };
            },
            else => @compileError("Holder.hold holds *NodeBase, *runtime.Instance or ?*runtime.Instance"),
        }
    }

    /// The bytes of the holds' own storage, beside the state that keeps this
    /// (the engine adapter's `outsideCounter` reads it for every state with a
    /// field of this type, and tells the collector; GitHub #784).
    pub fn outsideBytes(self: *const Holder) usize {
        return self.holds.len * @sizeOf(Hold);
    }

    /// The node of hold `index` (see `Hold.get`).
    pub fn get(self: *const Holder, index: usize) ?*runtime.Instance {
        if (index >= self.holds.len) return null;
        return self.holds[index].get();
    }

    /// `get`'s node, by its tree node.
    pub inline fn baseAt(self: *const Holder, index: usize) ?*NodeBase {
        if (index >= self.holds.len) return null;
        return Hold.treeNodeOf(self.holds[index].get() orelse return null);
    }

    /// Let every node go: the holder is cleared or going. No engine call, so
    /// safe in any teardown.
    pub fn release(self: *Holder) void {
        for (self.holds) |*held| held.unlink();
        if (self.holds.len != 0) self.allocator.free(self.holds);
        self.holds = &.{};
    }

    /// The collector's pause: every held node's wrappers (`TreesNamed`).
    pub fn trace(self: *const Holder, tracer: *engine.Tracer) void {
        var named: TreesNamed = .{};
        for (self.holds) |*held| named.trace(held, tracer);
    }
};

/// The nodes of a static NodeList, in its order, held for script.
///
/// What querySelectorAll() finds is all in one tree, that of the node it was asked of, and a tree lives as long as anything of it is
/// held (decision D1, docs/refcount-design.md 1.4). So the tree keeps the list's nodes, by one counted reference on that node, and the list
/// names each by its address, until an element is about to leave a tree of the document: then every list that counts on one holds each
/// of its nodes by itself (`TreeLists.holdEach`), as every list did from the start. A search that found the 53,729 elements of a page
/// read three more lines of the cache for each of them, a reference taken and one given back, and nearly every list has ended before
/// the page takes out an element.
///
/// A list of a node or two holds them, in its own State: that costs no more than to count on the tree, and nobody has to be told.
///
/// Blink's list is an array of traced members (core/dom/static_node_list.h), which a collection visits one by one; WebKit's a
/// `Vector<Ref<Node>>`, Gecko's nsSimpleContentList an array of counted ones: each pays for each node when it is made or while it lives.
pub const ListNodes = struct {
    kept: Kept = .{ .few = @splat(.{}) },
    len: u32 = 0,
    how: packed struct(u32) {
        way: Way = .few,
        /// How many nodes the array has room for.
        room: u30 = 0,
    } = .{},

    const most_few = 2;

    const Way = enum(u2) {
        /// A hold for each, here.
        few,
        /// An array of a hold for each.
        each,
        /// The tree of the node that was searched, which is held; an array of the nodes.
        tree,
        /// `tree`, with an array that another list, or the answer that a document remembers, was given first: that one tells the
        /// collector of it.
        lent,
    };

    const Kept = extern union {
        few: [most_few]Hold,
        tree: extern struct { searched: Hold, nodes: [*]*NodeBase },
        each: [*]Hold,
    };

    /// Hold each of `nodes`, which can be of many trees. The list has none yet; `allocator` is its Browser's, here and below.
    pub fn hold(self: *ListNodes, allocator: Allocator, nodes: []const *runtime.Instance) Allocator.Error!void {
        invariant.assert(self.len == 0, @src());
        for (try self.room(allocator, nodes.len), nodes) |*slot, node| {
            const held = Holder.resolve(*runtime.Instance, node) orelse continue;
            slot.link(held.node, held.base);
        }
    }

    /// `hold` for the tree nodes, each of which stands.
    fn holdNodes(self: *ListNodes, allocator: Allocator, nodes: []const *NodeBase) Allocator.Error!void {
        for (try self.room(allocator, nodes.len), nodes) |*slot, node| slot.link(node.instance(), node);
    }

    /// Room for `count` holds, all empty, in place of what the list has.
    fn room(self: *ListNodes, allocator: Allocator, count: usize) Allocator.Error![]Hold {
        if (count <= most_few) {
            self.* = .{ .len = @intCast(count) };
            return self.kept.few[0..count];
        }
        const each = try allocator.alloc(Hold, count);
        @memset(each, .{});
        self.* = .{ .kept = .{ .each = each.ptr }, .len = @intCast(count), .how = .{ .way = .each, .room = @intCast(count) } };
        return each;
    }

    /// Whether a tree keeps the nodes.
    fn inTree(self: *const ListNodes) callconv(hot) bool {
        return @backingInt(self.how.way) >= @backingInt(Way.tree);
    }

    /// Whoever fills an array for `take` begins it with these, which are no finds (selector.answer.Shared).
    pub const no_finds: [Shared.head_words]*NodeBase = @splat(@ptrFromInt(@alignOf(NodeBase)));

    /// Be `found`, the elements that a search of `searched` found below it, behind `no_finds`, for `list`, which
    /// has none yet. The list takes its array, but one that is `borrowed`.
    pub fn take(self: *ListNodes, allocator: Allocator, list: *runtime.Instance, searched: *NodeBase, found: *std.ArrayList(*NodeBase), borrowed: bool) Allocator.Error!void {
        invariant.assert(self.len == 0, @src());
        const finds = found.items[Shared.head_words..];
        const count = finds.len;
        if (count <= most_few) return self.holdNodes(allocator, finds);
        // Of no document that is alive, or with no memory to be remembered in, nobody would say when a node leaves the tree.
        const document = searched.getNodeDocument() orelse return self.holdNodes(allocator, finds);
        const lists = TreeLists.of(document) orelse return self.holdNodes(allocator, finds);
        lists.add(document, list, self) catch return self.holdNodes(allocator, finds);
        const nodes = if (borrowed) try allocator.dupe(*NodeBase, found.items) else found.allocatedSlice();
        if (!borrowed) found.* = .empty;
        self.standIn(document, searched, @ptrCast(Shared.begin(@ptrCast(nodes))), count, .{ .way = .tree, .room = @intCast(nodes.len) });
    }

    /// Be what `answer` remembers of a search of `searched`, whose document is `document`, for `list`, which has none yet.
    pub fn takeAgain(self: *ListNodes, allocator: Allocator, list: *runtime.Instance, searched: *NodeBase, answer: *const Answer) Allocator.Error!void {
        invariant.assert(self.len == 0, @src());
        // (Its array has not gone with a list since it was asked for: nothing in between lets one end.)
        invariant.assert(answer.stamp != 0, @src());
        const finds: []const *NodeBase = @ptrCast(answer.addresses());
        if (!answer.isShared()) return self.holdNodes(allocator, finds);
        const document = searched.getNodeDocument() orelse return self.holdNodes(allocator, finds);
        const lists = TreeLists.of(document) orelse return self.holdNodes(allocator, finds);
        lists.add(document, list, self) catch return self.holdNodes(allocator, finds);
        Shared.hold(answer.found.shared);
        self.standIn(document, searched, @ptrCast(answer.found.shared), finds.len, .{ .way = .lent });
    }

    /// What the list was given of a search, for an answer to remember: the nodes themselves or their array. Null where each is held.
    pub fn lend(self: *const ListNodes) ?Answer {
        var out: Answer = .{ .len = self.len, .whole = true };
        switch (self.how.way) {
            .few => for (self.kept.few[0..self.len], out.found.few[0..self.len]) |*held, *address| {
                address.* = @intFromPtr(Hold.treeNodeOf(held.get() orelse return null));
            },
            .tree, .lent => out.found = .{ .shared = @ptrCast(self.kept.tree.nodes) },
            .each => return null,
        }
        return out;
    }

    /// The tree of `searched` keeps the `count` nodes at `nodes`.
    fn standIn(self: *ListNodes, document: *NodeBase, searched: *NodeBase, nodes: [*]*NodeBase, count: usize, how: @FieldType(ListNodes, "how")) void {
        self.* = .{ .kept = .{ .tree = .{ .searched = .{}, .nodes = nodes } }, .len = @intCast(count), .how = how };
        self.kept.tree.searched.link(searched.instance(), searched);
        const bits = document.documentBits();
        bits.tree_lists = true;
        if (!searched.is_connected and searched != document) bits.detached_tree_lists = true;
    }

    /// The tree keeps the nodes: hold each from here on, and not the tree.
    fn holdEach(self: *ListNodes, allocator: Allocator) Allocator.Error!void {
        const nodes = self.kept.tree.nodes;
        var searched = self.kept.tree.searched;
        try self.holdNodes(allocator, nodes[0..self.len]);
        Shared.letGo(@ptrCast(nodes), allocator);
        searched.unlink();
    }

    /// The hold of each node, where it has one.
    inline fn holds(self: *const ListNodes) []const Hold {
        return switch (self.how.way) {
            .few => self.kept.few[0..self.len],
            .each => self.kept.each[0..self.len],
            .tree, .lent => invariant.fail(@src(), "the nodes that a tree keeps have no holds"),
        };
    }

    /// The nodes that a tree keeps; none of a tree that the Browser's final sweep has freed (see `Hold.get`).
    inline fn treeNodes(self: *const ListNodes) []const *NodeBase {
        return if (self.kept.tree.searched.get() != null) self.kept.tree.nodes[0..self.len] else &.{};
    }

    /// The node at `index`, or null past the last (and see `Hold.get`).
    pub inline fn baseAt(self: *const ListNodes, index: usize) ?*NodeBase {
        if (self.inTree()) {
            const nodes = self.treeNodes();
            return if (index < nodes.len) nodes[index] else null;
        }
        const each = self.holds();
        return if (index < each.len) Hold.treeNodeOf(each[index].get() orelse return null) else null;
    }

    pub fn get(self: *const ListNodes, index: usize) ?*runtime.Instance {
        return (self.baseAt(index) orelse return null).registeredInstance();
    }

    /// The nodes from `from` on, in order: as many as `nodes` has room for, and how many there were before one that `get` has none of.
    pub fn run(self: *const ListNodes, from: usize, nodes: []*const NodeBase) u32 {
        if (self.inTree()) {
            const all = self.treeNodes();
            const rest = all[@min(from, all.len)..];
            const count = @min(rest.len, nodes.len);
            @memcpy(nodes[0..count], rest[0..count]);
            return @intCast(count);
        }
        const all = self.holds();
        const rest = all[@min(from, all.len)..];
        const count = @min(rest.len, nodes.len);
        for (rest[0..count], nodes[0..count], 0..) |*held, *node, at| node.* = Hold.treeNodeOf(held.get() orelse return @intCast(at));
        return @intCast(count);
    }

    /// The first index from `from` on whose node is `node`.
    pub fn placeOf(self: *const ListNodes, node: *const NodeBase, from: usize) ?u32 {
        if (self.inTree()) {
            const all = self.treeNodes();
            const start = @min(from, all.len);
            for (all[start..], start..) |one, at| if (one == node) return @intCast(at);
            return null;
        }
        const wanted = node.registeredInstance() orelse return null;
        const all = self.holds();
        const start = @min(from, all.len);
        for (all[start..], start..) |*held, at| {
            if (held.node == wanted and held.get() != null) return @intCast(at);
        }
        return null;
    }

    /// The bytes of the array (`Holder.outsideBytes`); of one that is `lent`, none.
    pub fn outsideBytes(self: *const ListNodes) usize {
        return self.how.room * @as(usize, if (self.inTree()) @sizeOf(*NodeBase) else @sizeOf(Hold));
    }

    /// Whether the list has nothing to end but a hold or two, and an array that it alone names or lets others keep
    /// (runtime.VTable.ends_plainly).
    pub fn endsPlainly(self: *const ListNodes) callconv(hot) bool {
        return self.how.way != .each and !keeps_node_edges;
    }

    /// What a list that `endsPlainly` holds goes: what that leaves with no hold is `queue`'s to end with the others of the run, or
    /// waits in the agent's.
    pub fn letGo(self: *ListNodes, list: *const runtime.Instance, queue: ?*runtime.gc.DeferredTeardown) void {
        if (self.inTree()) return self.letTreeGo(runtime.allocatorOf(list), queue);
        for (self.kept.few[0..self.len]) |*held| held.leave(queue);
        self.* = .{};
    }

    fn letTreeGo(self: *ListNodes, allocator: Allocator, queue: ?*runtime.gc.DeferredTeardown) void {
        Shared.letGo(@ptrCast(self.kept.tree.nodes), allocator);
        self.kept.tree.searched.leave(queue);
        self.* = .{};
    }

    /// Let every node go: the list is going. No engine call, so safe in any teardown.
    pub fn release(self: *ListNodes, allocator: Allocator) void {
        if (self.inTree()) return self.letTreeGo(allocator, null);
        const holds_of = if (self.how.way == .few) self.kept.few[0..self.len] else self.kept.each[0..self.len];
        for (holds_of) |*held| held.unlink();
        if (self.how.way == .each) allocator.free(holds_of);
        self.* = .{};
    }

    /// The collector's pause: every node's wrappers (`TreesNamed`), or those of the tree that keeps them.
    pub fn trace(self: *const ListNodes, tracer: *engine.Tracer) void {
        if (self.inTree()) return self.kept.tree.searched.trace(tracer);
        var named: TreesNamed = .{};
        for (self.holds()) |*held| named.trace(held, tracer);
    }
};

/// The static lists that count on a tree of one document to keep their nodes (`ListNodes`). The document has them, beside its other
/// query caches (tree_ordered_map.QueryCaches), and says in its bits whether there may be one (NodeBase.DocumentBits.listsCountOn).
/// Whoever takes an element out of a tree asks that first, before it looks at what holds the element or anything below it, and calls
/// `holdEach`. A Debug build looks at each unlink of an element (`checkLeaving`).
///
/// EVERY WAY AN ELEMENT LEAVES A TREE, and the line that tells the lists; in dom.mutation where no other file is named, by its
/// `listsHoldEach`:
/// - "Remove", which all of the standard's algorithms run that take a node out and none of the below does for: a removal, an insertion of
///   a node that has a parent, a replacement, a Range's deletion and extraction, the parser's adoption agency and foster parenting:
///   `removeHeldMoving`.
/// - A direct writer's removal of a node or a few: `Going.ask`.
/// - "Replace all" of children that nobody holds, for textContent, innerHTML, replaceChildren() and document.open(): `dropChildren`, at
///   each child, since a child before it may have run script.
/// - The children of a fragment that is inserted, by a direct writer: `insertChildrenWith`. The fast parser's fragment is emptied by
///   `forgetUnnotifiedChildren`, which tells none: no script has reached it.
/// - moveBefore(): `unlinkForMove`.
/// - An adoption, which changes no link: `carryDocumentBits`; `leavesNoFact` sends a direct writer there.
/// - The copies that a clone takes back when it fails: `takeBack`, which tells none: no script has reached them.
/// - The teardown of a dead tree, by dom.tree_teardown and dom.plain_teardown: tells none, since a tree that a list counts on is held. So is
///   a document whose frame, window or realm ends: it lives until the list does. The Browser's final sweep frees every node
///   whatever holds it, and a list then finds the node that was searched gone, by its generation, and answers no node.
pub const TreeLists = struct {
    allocator: Allocator,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    /// How many there were when the last collection was over, or when they were last gone through, and whether there was no room since then.
    seen: usize = 0,
    was_full: bool = false,
    /// The nodes that stay until the Browser ends, because there was no memory to hold them (`holdEach`).
    kept_for_good: u64 = 0,

    /// A list by its Instance and that one's generation: a list that ends says nothing here, so it writes nothing of a document that
    /// went before it in the Browser's final sweep.
    const Entry = struct {
        list: *runtime.Instance,
        generation: u64,
        nodes: *ListNodes,

        /// The list's nodes while a tree keeps them.
        fn standing(self: Entry) ?*ListNodes {
            return if (nodeStillLive(self.list, self.generation) and self.nodes.inTree()) self.nodes else null;
        }
    };

    fn of(document: *NodeBase) ?*TreeLists {
        return tree_ordered_map.treeLists(document.registeredInstance() orelse return null);
    }

    pub fn deinit(self: *TreeLists) void {
        self.entries.deinit(self.allocator);
    }

    /// Remember `list`, whose nodes are `nodes`, of `document`. A full array first drops the lists that have ended, and grows while more than
    /// half of it stands, so an entry costs a look or two. Its room is as much as the page needs between two collections, and goes when it
    /// needs so much no more: `collectionOver`, `rest`.
    fn add(self: *TreeLists, document: *NodeBase, list: *runtime.Instance, nodes: *ListNodes) Allocator.Error!void {
        const capacity = self.entries.capacity;
        if (self.entries.items.len == capacity) {
            self.takeOutEnded();
            self.was_full = true;
            if (2 * self.entries.items.len >= capacity) try self.entries.ensureTotalCapacityPrecise(self.allocator, @max(16, 2 * capacity));
            if (self.entries.capacity >= many) tree_ordered_map.makeIndexFor(self, document);
        }
        self.entries.appendAssumeCapacity(.{ .list = list, .generation = runtime.SlabAllocator.generationOf(list), .nodes = nodes });
    }

    /// So many entries are worth an index, by which the event loop finds them (query_index.collectionOver, `releaseAll`).
    const many = 1024;
    /// Room for so few is left where it is.
    const few = 64;

    /// The entries of the lists that have ended go.
    noinline fn takeOutEnded(self: *TreeLists) void {
        var stand: usize = 0;
        for (self.entries.items) |entry| {
            if (entry.standing() == null) continue;
            self.entries.items[stand] = entry;
            stand += 1;
        }
        self.entries.shrinkRetainingCapacity(stand);
        self.seen = stand;
    }

    /// A collection is over. Where few lists have come since the last one, those that have ended go, with the room: a loop had made
    /// 26,000, and that were 600 KB (GitHub #2424). One that goes on needs it again at once, and is not made to let it grow anew after each
    /// collection (GitHub #2479).
    pub fn collectionOver(self: *TreeLists) void {
        const capacity = self.entries.capacity;
        const came = if (self.was_full) capacity else self.entries.items.len - self.seen;
        self.was_full = false;
        self.seen = self.entries.items.len;
        if (capacity > few and 4 * came < capacity) self.letRoomGo(2 * came);
    }

    /// The page rests.
    pub fn rest(self: *TreeLists) void {
        self.was_full = false;
        if (self.entries.capacity > few) self.letRoomGo(0) else self.takeOutEnded();
    }

    /// The lists that have ended go, and the room but for `least` and for twice those that stand.
    fn letRoomGo(self: *TreeLists, least: usize) void {
        self.takeOutEnded();
        const room = @max(16, least, 2 * self.entries.items.len);
        if (self.entries.capacity <= room) return;
        var smaller = std.ArrayListUnmanaged(Entry).initCapacity(self.allocator, room) catch return;
        smaller.appendSliceAssumeCapacity(self.entries.items);
        self.entries.deinit(self.allocator);
        self.entries = smaller;
    }

    /// An element is about to leave a tree of `document`, or a tree the document itself: each list that counts on one holds each of its
    /// nodes from here on.
    pub noinline fn holdEach(document: *NodeBase) void {
        const bits = document.documentBits();
        bits.tree_lists = false;
        bits.detached_tree_lists = false;
        const self = of(document) orelse return;
        for (self.entries.items) |entry| {
            const nodes = entry.standing() orelse continue;
            if (nodes.holdEach(runtime.allocatorOf(entry.list))) engine.instanceStorageChanged(entry.list) else |_| {
                // A removal cannot fail for a list that it knows nothing of. The references need no memory, and what gives one back does:
                // each node has one that nobody ends.
                for (nodes.kept.tree.nodes[0..nodes.len]) |node| refcount.holderRef(node);
                self.kept_for_good += nodes.len;
                log.warn("no memory to hold the {d} nodes of a static list one by one: they stay until the Browser ends", .{nodes.len});
            }
        }
        self.entries.clearRetainingCapacity();
        self.seen = 0;
    }

    /// Debug: `child`, about to be unlinked from `parent`, is in no tree that a list counts on.
    pub fn checkLeaving(parent: *NodeBase, child: *const NodeBase) void {
        if (child.node_type != NodeBase.ELEMENT_NODE) return;
        // (A tree that is taken apart after its document was: its node is a document's no more.)
        const document = parent.nodeDocumentUncounted() orelse return;
        if (document.node_type != NodeBase.DOCUMENT_NODE or !document.documentBits().tree_lists) return;
        const self = of(document) orelse return;
        // A dead tree is taken apart too, whose links are all that can be read of it.
        const leaves = rootOf(parent);
        for (self.entries.items) |entry| {
            const nodes = entry.standing() orelse continue;
            if (rootOf(Hold.treeNodeOf(nodes.kept.tree.searched.get() orelse continue)) != leaves) continue;
            invariant.fail(@src(), "an element leaves a tree that a static list counts on to keep its nodes: who unlinks it calls TreeLists.holdEach first, before it looks at what holds the element");
        }
    }

    fn rootOf(node: *NodeBase) *NodeBase {
        var current = node;
        while (current.parent_node) |parent| current = parent;
        return current;
    }
};

/// The trees one holder has named to the collector so far, over its holds in
/// its own order, so that the nodes of one tree name it once. A connected
/// node's tree is its document's, named once per holder; a node whose parent
/// is the previous held node's parent, or the previous held node itself, is
/// in a tree already named - querySelectorAll's tree order makes that the
/// common case - so its trees are not looked up again; its own wrapper, if it
/// has one, was named with that tree (a wrapped node is held, so the walk
/// enters it).
pub const TreesNamed = struct {
    last: ?*NodeBase = null,
    last_document: ?*NodeBase = null,

    /// In the collector's pause: the wrappers of `held`'s node and of its
    /// trees (`Hold.trace`), unless a hold before it named them.
    pub fn trace(self: *TreesNamed, held: *const Hold, tracer: *engine.Tracer) void {
        const base = Hold.treeNodeOf(held.get() orelse return);
        // Connected: its tree is its document's, named once.
        if (wrapper_tracing.connectedDocument(base)) |document| {
            if (document != self.last_document) wrapper_tracing.traceHeld(document, tracer);
            self.last_document = document;
            return;
        }
        const previous = self.last;
        self.last = base;
        const parent = base.parent_node orelse return wrapper_tracing.traceHeld(base, tracer);
        if (previous) |before| if (parent == before.parent_node or parent == before) return;
        wrapper_tracing.traceHeld(base, tracer);
    }
};

/// The root of `node`'s host-including tree: the root of its tree, or - when
/// that root is a fragment with a host (a template's contents, a shadow root)
/// - the host-including root of the host.
pub fn hostIncludingRoot(node: *NodeBase) *NodeBase {
    var current = node;
    while (true) {
        if (current.parent_node) |parent| {
            current = parent;
            continue;
        }
        current = hostOfRoot(current) orelse return current;
    }
}

/// Whether `root` - a parentless node - is a host-including inclusive
/// ancestor of `node` (DOM: "either A is an inclusive ancestor of B, or B's
/// root has a non-null host and A is a host-including inclusive ancestor of
/// B's root's host"). The walk stops early at `known_outside`, a node already
/// known not to be under `root`.
pub fn isUnderRoot(node: *NodeBase, root: *NodeBase, known_outside: ?*NodeBase) bool {
    var current = node;
    while (true) {
        if (current == root) return true;
        if (known_outside) |outside| if (current == outside) return false;
        if (current.parent_node) |parent| {
            current = parent;
            continue;
        }
        current = hostOfRoot(current) orelse return false;
    }
}

/// The host of a parentless fragment - a template's contents or a shadow
/// root - or null.
fn hostOfRoot(root: *NodeBase) ?*NodeBase {
    if (root.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return null;
    const opaque_instance = instance_bridge.getInstance(root) orelse return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(opaque_instance));
    if (template_contents.host(instance)) |host| return instance_bridge.getNodeBase(@ptrCast(host));
    if (isShadowRoot(root)) {
        const host = interfaces.ShadowRoot.get_host(instance) catch return null;
        return instance_bridge.getNodeBase(@ptrCast(host));
    }
    return null;
}

fn isShadowRoot(node: *NodeBase) bool {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return false;
    const opaque_instance = instance_bridge.getInstance(node) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(opaque_instance));
    return instance.stateAs(interfaces.ShadowRoot.State) != null;
}
