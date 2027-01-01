//! Instance Bridge - Bidirectional conversion between runtime.Instance and NodeBase
//!
//! This module provides the bridge layer that allows WebIDL impls (using runtime.Instance)
//! to delegate tree operations to src/dom (using NodeBase).
//!
//! - NodeBase -> Instance: a field of the node (its owner word: `NodeBase.instance`
//!   for code that holds a live node, `NodeBase.registeredInstance` - null once
//!   the node is released - for everything `getInstance` serves).
//! - Instance -> NodeBase: the node's own state, read through the hook Node
//!   installs (`install`, `node_base_of`): Node keeps its NodeBase in its
//!   InternalState, which lives in the instance's own generated State
//!   (runtime.OwnState). No table and no lock: lane perf2, batch 2
//!   (tmp/plans/perf2b2-design.md) retired the per-Browser map, its mutex
//!   and its direct-mapped cache, which took 1-6% of the DOM rows it served
//!   (insert per node made, lookup per call, remove per node freed). Blink
//!   and WebKit hold the tree in the node object itself; so does Crane's
//!   NodeBase, and the instance reaches it through its own state.
//!
//! Usage:
//! ```zig
//! const bridge = @import("dom").instance_bridge;
//!
//! // In Node.zig impl:
//! fn insertNode(node: *runtime.Instance, parent: *runtime.Instance, child: ?*runtime.Instance) !void {
//!     const node_base = bridge.getNodeBase(node) orelse return error.InvalidStateError;
//!     const parent_base = bridge.getNodeBase(parent) orelse return error.InvalidStateError;
//!     const child_base = if (child) |c| bridge.getNodeBase(c) else null;
//!
//!     try dom.mutation.insert(node_base, parent_base, child_base, false);
//! }
//! ```
//!
//! lint-impls: hook for Node

const std = @import("std");
const hot = @import("invariant").hot;
const NodeBase = @import("node_base.zig").NodeBase;
const refcount_audit = @import("refcount_audit.zig");
const inspector_probes = @import("inspector_probes.zig");
const runtime = @import("runtime");
const Known = @import("hook.zig").Known;

/// Placeholder type for the bridge context
/// This will be populated when Node.zig InternalState is updated
pub const BridgeContext = struct {
    /// The NodeBase embedded in InternalState
    node_base: *NodeBase,
    /// Back-pointer to the runtime.Instance
    instance: *anyopaque,
};

/// One Browser's bridge: its counts (a side table of its runtime.BrowserScope,
/// `.node_bases`, instances B1). The Instance -> NodeBase answer is the node's
/// own (`getNodeBase`); what is left here is counted.
///
/// `dead_slot_lookups` is written by any thread. It was made atomic when the V8
/// wrapper cache asked `getNodeBase` about every platform object, a worker's
/// included (lane tsanfix1). Since the wrapper redesign that is no longer so:
/// every adapter call is gated on `vtable.counted` first (node_wrappers.zig
/// `targetOf`, wrapper_cache.zig), and a worker reaches no node through the
/// adapter (the deep review's appendix-wr1 F10). A caller on another thread
/// that holds a stale instance still lands there, so it stays atomic. `live`
/// has one writer (`nodesMade`).
pub const Bridge = struct {
    /// How many nodes are registered: made and not yet torn down
    /// (`entryCount`). One thread writes it, its Browser's window agent's,
    /// which makes and tears down every node: a load and a store, and no
    /// locked read-modify-write. A Debug build checks the thread at every
    /// write: `nodesMade`, `nodesGone` and `treesGone`, the only writers,
    /// count the nodes' bytes in the same call, and ExternalMemory
    /// (`checkThread`) panics on any other thread than its agent's.
    live: std.atomic.Value(usize) = .init(0),
    /// How many `getNodeBase` calls asked about a slot that was freed: a
    /// caller that still holds a pointer to an instance gone from the slab.
    /// The slab is the Browser's, shared by its window thread and its
    /// workers', and its free list is LIFO, so such a read races the next
    /// allocation on any thread (lane tsanfix1, F2: a worker's wrapper cache
    /// read the slot of an instance it had just freed while the window thread
    /// reissued it). Single-threaded the read answers null and is invisible,
    /// so tests count it (`deadSlotLookups`).
    dead_slot_lookups: std.atomic.Value(usize) = .init(0),
    /// What the last clone read of its documents, for the next.
    last_clone: @import("node_copy.zig").Last = .{},
    /// The documents that keep prepared elements, linked by them
    /// (dom.prepared_elements): the window agent's thread's.
    prepared: ?*@import("prepared_elements.zig").PreparedElements = null,
    /// What its nodes left when they died, that a safe point has something to do with: the documents' storages, and the blocks
    /// below.
    dead: runtime.DeadOfNodes = .{},
    /// The blocks that its dead nodes' listeners were in (dom.listener_blocks).
    listener_blocks: @import("listener_blocks.zig").Blocks = .{},
    /// A Debug build's count of the dead elements' storages its safe points opened (dom.prepared_elements.opened).
    storages_opened: if (@import("builtin").mode == .debug) usize else void = if (@import("builtin").mode == .debug) 0 else {},

    pub fn init(allocator: std.mem.Allocator) Bridge {
        _ = allocator;
        return .{};
    }

    pub fn deinit(self: *Bridge) void {
        self.listener_blocks.deinit();
        self.* = undefined;
    }

    /// `n` nodes that hold `bytes` were registered (`storageBytes`). A locked add for each node
    /// made and each torn down was 10% of the cycles of cloning a tree and dropping the copy
    /// (GitHub #775). Another thread may read the count (`entryCount`).
    inline fn nodesMade(self: *Bridge, scope: *runtime.BrowserScope, n: usize, bytes: usize) void {
        scope.dom_memory.add(bytes);
        self.live.store(self.live.load(.monotonic) + n, .monotonic);
    }

    /// `nodesMade` for one node script makes by itself, which has its wrapper before script goes on.
    inline fn nodeMadeForScript(self: *Bridge, scope: *runtime.BrowserScope, bytes: usize) void {
        scope.dom_memory.addMade(bytes);
        self.live.store(self.live.load(.monotonic) + 1, .monotonic);
    }

    /// `n` registered nodes that hold `bytes` were torn down.
    inline fn nodesGone(self: *Bridge, scope: *runtime.BrowserScope, n: usize, bytes: usize) void {
        scope.dom_memory.sub(bytes);
        self.live.store(self.live.load(.monotonic) - n, .monotonic);
    }

    /// `nodesGone` for nodes that were whole trees, decided dead and freed at once.
    inline fn treesGone(self: *Bridge, scope: *runtime.BrowserScope, n: usize, bytes: usize) void {
        scope.dom_memory.freeDead(bytes);
        self.live.store(self.live.load(.monotonic) - n, .monotonic);
    }
};

/// What Node supplies: a node's NodeBase, from its own state.
pub const Implementation = struct {
    /// `instance`'s NodeBase, or null when it is no node or its NodeBase is
    /// gone (torn down). Reads only `instance`; no lock, no allocation.
    node_base_of: *const fn (instance: *runtime.Instance) ?*NodeBase,
    /// The byte offset of the NodeBase in Node's own generated State
    /// (Node.State), which Node's impl computes at comptime from its own
    /// types: what dom.element_data.ofNode composes with Element's offsets
    /// to read an element's data from its NodeBase (lane sel667, GitHub #672,
    /// [ruling sel667-1] B1a).
    node_base_offset: usize = 0,
};

var implementation: Known(Implementation) = .init(null);

/// Called by Node's installHooks, once, at process start.
pub fn install(comptime impl: Implementation) void {
    implementation.install(impl);
}

/// `Implementation.node_base_offset`: where a NodeBase sits in Node.State.
pub fn nodeBaseOffset() callconv(hot) usize {
    return (implementation.get() orelse return 0).node_base_offset;
}

/// The slab generation of `instance`'s slot: `dead_generation` once freed.
fn generationOf(instance: *anyopaque) u64 {
    return runtime.SlabAllocator.generationOf(@ptrCast(@alignCast(instance)));
}

/// The Browser of `instance` - a runtime.Instance - read from its address.
fn scopeOf(instance: *anyopaque) *runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance(@ptrCast(@alignCast(instance)));
}

/// `instance`'s Browser's bridge, if it has one.
fn bridgeOf(instance: *anyopaque) ?*Bridge {
    return scopeOf(instance).existingTable(.node_bases, Bridge);
}

/// How many times `getNodeBase` was asked about a freed slot of `scope`'s
/// Browser (`Bridge.dead_slot_lookups`), for tests: every such call is a read
/// after the free.
pub fn deadSlotLookups(scope: *runtime.BrowserScope) usize {
    const bridge = scope.existingTable(.node_bases, Bridge) orelse return 0;
    return bridge.dead_slot_lookups.load(.monotonic);
}

/// How many nodes `scope`'s Browser has registered and not torn down.
///
/// Exposed for the memory benchmarks and the agent's end
/// (refcount_teardown.agentEnded): a count that rises with created-and-
/// discarded nodes is nodes nothing tears down.
pub fn entryCount(scope: *runtime.BrowserScope) usize {
    const bridge = scope.existingTable(.node_bases, Bridge) orelse return 0;
    return bridge.live.load(.monotonic);
}

/// Call `visit` with each registered node's NodeBase of `scope`'s Browser, at
/// most `limit` of them (diagnostics: refcount_teardown.agentEnded): a walk of
/// the Browser's slab, so only where no other thread makes or frees objects
/// (SlabAllocator.forEachLive). `visit` must not make objects.
pub fn visitNodes(scope: *runtime.BrowserScope, limit: usize, context: anytype, comptime visit: fn (@TypeOf(context), *NodeBase) void) void {
    const Walk = struct {
        context: @TypeOf(context),
        limit: usize,
        seen: usize = 0,
        fn each(self: *@This(), instance: *runtime.Instance) void {
            if (self.seen == self.limit) return;
            const node_base = getNodeBaseUnaudited(instance) orelse return;
            // Made and not yet registered (inside Node's initOwn): not a node yet.
            if (node_base.registeredInstance() == null) return;
            self.seen += 1;
            visit(self.context, node_base);
        }
    };
    var walk: Walk = .{ .context = context, .limit = limit };
    scope.slab.forEachLive(&walk, Walk.each);
}

/// Register a node: its NodeBase names its instance, and the Browser counts
/// it - its node count and its DOM memory.
///
/// Called once, by Node's initOwn, when both the Instance and its NodeBase
/// exist (the NodeBase is in Node's state from then on: `getNodeBase`).
pub fn register(instance: *anyopaque, node_base: *NodeBase) !void {
    const scope = scopeOf(instance);
    const bridge = try scope.table(.node_bases, Bridge);
    // An instance registered again is already counted.
    const node: *runtime.Instance = @ptrCast(@alignCast(instance));
    const fresh = node_base.registeredInstance() != node;
    node_base.setOwnerInstance(node);
    // A node holder's walk asks it for what it holds (dom.wrapper_tracing).
    node_base.traces_held.by_type = node.vtable.trace_held_nodes != null;
    if (!fresh) return;
    // The Browser's DOM grew by the node's storage, once per node: its window
    // agent's engine is told (runtime.gc.ExternalMemory).
    bridge.nodesMade(scope, 1, storageBytes(node));
    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): Blink's Node constructor calls probe::NodeCreated, which an
    // agent capturing node stack traces answers with the running script's
    // stack (DOM.setNodeStackTracesEnabled).
    if (inspector_probes.active()) inspector_probes.nodeCreated(node);
}

/// `register` for the copy a clone makes from its source (dom.node_copy), but for its counts,
/// which its clone gives for several copies at once (`registerCopies`): `bytes` is what
/// `storageBytes` answers for the copy's type. No DOM agent is told: a clone makes no copy so
/// while one records each new node.
pub inline fn registerCopy(bridge: *Bridge, scope: *runtime.BrowserScope, instance: *runtime.Instance, node_base: *NodeBase, comptime bytes: usize) void {
    if (@import("builtin").mode == .debug) {
        const invariant = @import("invariant");
        invariant.assert(scopeOf(instance) == scope and bridgeOf(instance) == bridge, @src());
        invariant.assert(storageBytes(instance) == bytes and !inspector_probes.recordsNewNodes(instance), @src());
    }
    node_base.setOwnerInstance(instance);
    node_base.traces_held.by_type = instance.vtable.trace_held_nodes != null;
}

/// The counts of `registerCopy`: `copies` nodes that hold `bytes`. A clone gives them before it
/// returns, whole or failed (dom.node_copy Destination.settle), so `entryCount` is exact wherever
/// one is not running - at the agent's end too.
pub inline fn registerCopies(bridge: *Bridge, scope: *runtime.BrowserScope, copies: usize, bytes: usize) void {
    bridge.nodesMade(scope, copies, bytes);
}

/// `registerCopies` for one element that script asked for and gets with its wrapper (dom.prepared_elements): when script
/// drops it the next young collection frees it, and the engine is told of it after that collection
/// (runtime.gc.ExternalMemory.made). Not for a copy or a parsed node, which come by the thousand behind one wrapper or none.
pub inline fn registerMade(bridge: *Bridge, scope: *runtime.BrowserScope, bytes: usize) void {
    bridge.nodeMadeForScript(scope, bytes);
}

/// `instance`, a registered node in no tree, got a wrapper it had not: a text, a comment, a fragment or a copy script just
/// made, most often. Its storage is as young as that wrapper (runtime.gc.ExternalMemory.youngFromHere).
pub inline fn youngFromHere(instance: *const runtime.Instance) void {
    runtime.BrowserScope.ofInstance(instance).dom_memory.youngFromHere(storageBytes(instance));
}

/// The native storage a registered node holds for as long as it lives, as
/// its Browser's DOM memory counts it (runtime.BrowserScope.dom_memory),
/// added here at its registration and subtracted at its teardown: its one
/// block (heap.node_head_bytes), as the heap holds it for its Instance and a
/// State of its type's size - which since lane perf2 batch 5 (Z7) IS the node: every
/// level's InternalState kept by value (runtime.OwnState) and the NodeBase in
/// Node's, counted once, here. The rest is counted where it is made and
/// freed (lane perf2 batch 4): an InternalState block an InstanceRegistry
/// makes for a node, at its arena class (runtime.own_state.nodeDomMemory),
/// and the NodeBase's rare data and registered observer entries
/// (NodeBase.domMemory) - so a node's total returns to 0 at its teardown.
/// What hangs off them (attribute values, text data, lists) is not counted.
/// Exact sizes, read from the allocators and the node's type.
pub fn storageBytes(instance: *const runtime.Instance) usize {
    return bytesOfState(instance.vtable.state_size, instance.vtable.state_align);
}

/// `storageBytes` of a node whose State has this size and alignment.
pub fn bytesOfState(state_size: usize, state_align: usize) usize {
    return runtime.SlabAllocator.nodeBytes(state_size, state_align);
}

/// Unregister a node being torn down: what `register` counted goes back, and
/// its NodeBase no longer names it.
///
/// Called by Node's teardown while its state still holds the NodeBase, just
/// before the NodeBase is freed.
pub fn unregister(instance: *anyopaque) void {
    const scope = scopeOf(instance);
    const bridge = scope.existingTable(.node_bases, Bridge) orelse return;
    const node_base = getNodeBaseUnaudited(instance) orelse return;
    if (@as(?*anyopaque, node_base.registeredInstance()) != @as(?*anyopaque, instance)) return;
    // Not strictly required - the field dies with the node - but clearing it
    // keeps a freed instance from being observable through a resurrected node.
    node_base.setOwnerInstance(null);
    bridge.nodesGone(scope, 1, storageBytes(@ptrCast(@alignCast(instance))));
}

/// `n` nodes of `scope`'s Browser, `bytes` of storage among them
/// (`storageBytes`), were freed the plain way (dom.plain_teardown):
/// `unregister`'s counts for all of them at once.
pub fn nodesFreed(scope: *runtime.BrowserScope, n: usize, bytes: usize) void {
    // Every node's registration made the bridge.
    scope.existingTable(.node_bases, Bridge).?.nodesGone(scope, n, bytes);
}

/// `nodesFreed` for nodes that were whole trees no queue ever had
/// (dom.plain_teardown Slice.freeLone): their bytes are decided dead and freed
/// here at once (ExternalMemory.freeDead).
pub fn loneNodesFreed(scope: *runtime.BrowserScope, n: usize, bytes: usize) void {
    scope.existingTable(.node_bases, Bridge).?.treesGone(scope, n, bytes);
}

/// Get the NodeBase for a runtime.Instance
///
/// Returns null if the instance is no node, its NodeBase is gone, or its
/// slot was freed.
pub fn getNodeBase(instance: *anyopaque) ?*NodeBase {
    const found = getNodeBaseUnaudited(instance);
    // Refcount step 6: a read of a node step 7 would have freed is reported.
    if (refcount_audit.on()) if (found) |node_base| refcount_audit.checkRead(node_base, .get_node_base, @returnAddress());
    return found;
}

/// `getNodeBase` without the zombie audit's report: the reference counting's
/// own walks (dom.refcount, dom.refcount_audit).
pub fn getNodeBaseUnaudited(instance: *anyopaque) ?*NodeBase {
    const impl = implementation.get() orelse return null;
    // A freed slot's first word is the slab's free-list pointer, not a
    // vtable. Node's hook reads the slot's stamp before anything of the
    // Instance (runtime.OwnState.get: a freed slot answers null without
    // its Instance being read), so the stamp is read ONCE on the way to a
    // live node; only a null answer reads it again, to count a read of a
    // freed slot. It was read twice on every call - here, then in the hook
    // (lane sel667, GitHub #672).
    if (impl.node_base_of(@ptrCast(@alignCast(instance)))) |node_base| return node_base;
    if (generationOf(instance) == runtime.SlabAllocator.dead_generation) {
        if (bridgeOf(instance)) |bridge| _ = bridge.dead_slot_lookups.fetchAdd(1, .monotonic);
    }
    return null;
}

/// Get the runtime.Instance for a NodeBase
///
/// Returns null if the NodeBase is not registered: its teardown released it
/// (or it is not made yet). THE LIVENESS FORM - NodeBase.registeredInstance -
/// for every caller: an impl handed a node by a hook or a walk does nothing
/// with one that is gone. Code that holds a live node and wants no branch
/// calls NodeBase.instance().
/// This is useful when src/dom needs to return nodes to WebIDL callers.
///
/// Example:
/// ```zig
/// // In a callback from src/dom:
/// fn onChildInserted(node_base: *NodeBase) void {
///     const instance = bridge.getInstance(node_base) orelse return;
///     // Now can call WebIDL interface methods on instance
/// }
/// ```
pub fn getInstance(node_base: *NodeBase) ?*anyopaque {
    // No map, no global state, no initialization order to get wrong: the owning
    // instance is a field of the node. Callers are unchanged.
    return node_base.registeredInstance();
}

/// Check if a NodeBase is from a registered runtime.Instance
pub fn isRuntimeInstance(node_base: *NodeBase) bool {
    return getInstance(node_base) != null;
}

/// Get the NodeBase for a runtime.Instance, typed
///
/// This is a convenience function that casts the opaque pointer.
/// Use when you have the concrete Instance type available.
pub fn getNodeBaseTyped(comptime T: type, instance: *T) ?*NodeBase {
    return getNodeBase(@ptrCast(instance));
}

/// Get the runtime.Instance for a NodeBase, typed
///
/// This is a convenience function that casts the opaque pointer.
/// Use when you know the concrete Instance type.
pub fn getInstanceTyped(comptime T: type, node_base: *NodeBase) ?*T {
    const ptr = getInstance(node_base) orelse return null;
    return @ptrCast(@alignCast(ptr));
}

// Tests: tests/dom/instance_bridge_test.zig.
