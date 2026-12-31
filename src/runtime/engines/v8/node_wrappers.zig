//! The V8 adapter's node wrappers (the wrapper redesign,
//! tmp/redesign/wrapper-redesign-design.md sections 3.3, 3.5, 4.1-4.5, 4.9
//! and 7's P2 and P4).
//!
//! A node's one wrapper per agent lives in the node itself: its
//! engine.NodeWrapperSlot (8 bytes of its NodeBase, reached only through
//! runtime.lifetime.slotOf) holds a `v8::TracedReference<v8::Object>` - Blink's
//! `ScriptWrappable::wrapper_` (a TraceWrapperV8Reference) - from the first
//! collection on that finds the wrapper alive. Until then the slot leads to a
//! word of the wrapper's anchor that has its address (young_nodes.zig). The
//! wrapper has no internal field: it points at a NodeAnchor on its agent's C++
//! heap through `v8::Object::Wrap` (v8_wrapper.cpp, "Node wrappers on the
//! agent's C++ heap"), which holds the slot. The slot's ADDRESS is the handle
//! every borrower of the node's wrapper gets (`wrapperOf`), read as P2's
//! in-place Global was, whichever of the two it has. A node wrapper never
//! enters the WrapperCache.
//!
//! - **Wrap** (`adopt`, from WrapperCache.set): the count first
//!   (runtime.lifetime.wrapperAcquired), then the anchor, the Wrap, the slot
//!   and the anchor registry (design 4.2). The binding's `box` holds the
//!   wrapper strongly until `arm` disposes it - or, while the node has a
//!   pending-activity keep, a root on its anchor holds it from `arm` on. Most
//!   are made in fewer steps, with no box (plain_node_wrap.zig).
//! - **Unwrap**: `Object::Unwrap` under the node anchors' tag, the anchor's
//!   slot, the node (runtime.lifetime.targetOfSlot), its instance
//!   (`instanceOfSlot`; design 4.3).
//! - **Collection**: V8's marker keeps a reachable wrapper's anchor, whose
//!   Trace keeps its slot. In the atomic pause the anchor registry's weak
//!   processing hands each dead anchor's slot here (`collected`): the slot
//!   written empty (raw: V8 frees the TracedNode in the same pause), the
//!   release recorded - no V8 call, no count change, no free. A
//!   young-generation collection that drops an unmodified wrapper lets the
//!   reference go itself, from its roots handler (v8_wrapper.cpp
//!   NodeWrapperRootsHandler, plain_node_wrap.zig `dropped`; a young one's:
//!   young_nodes.zig `judge`), and records only what may be the last hold of
//!   its node's tree.
//!   After the collection, at the agent's safe point (v8_wrapper.cpp
//!   `runQueuedFinalizers`, never inside the collector: lane v8up's
//!   finalizer queue, which the releases join where the collection records
//!   them, as every other finalizer joins it in V8's first pass -
//!   `noteNodeWrappersCollected`), `drainCallback` releases
//!   the recorded references - unless a walk holds the agent's teardowns
//!   (engine.deferTeardowns), whose last resume drains instead. A release
//!   only counts: a tree it leaves with no hold is queued by the counts
//!   (dom.refcount_teardown) - A COLLECTION NEVER FREES A NODE.
//! - **A realm's end** frees no node (refcount step 7b, lane rc7b): the
//!   releases its collected wrappers still owe run (`releaseRealm`, before
//!   the realm's teardown judges its trees), and the counts decide the rest.
//!   A node a live wrapper still reaches - script of another realm may hold
//!   it - keeps its tree until that wrapper goes, as Blink keeps a node past
//!   its frame (LocalWindowProxy::DisposeContext leaves node wrappers alone).
//!   Step 7a's net - a realm's detached trees freed at its end whatever their
//!   counts, and an ended realm's trees when their last wrapper went - is
//!   gone: the realm's end lets go of the references the realm itself held
//!   (its Window's, its documents' tasks, its watchers), so a tree only its
//!   own work held is the counts' to free like any other.
//! - **A wrap between the collection and the drain** makes a new wrapper with
//!   its own reference; the drain releases the collected one's only (refcount
//!   design 2.1, "wrapped again between the passes").
//! - **Keeps** (engine.keepPlatformObjectAlive on a node: pending activity, a
//!   window's document): the agent's keep table, counted. While a keep
//!   remains the wrapper's anchor is a traced root (a cppgc::Persistent: its
//!   own slot only, design 7 P4); in a detached realm the wrapper is kept by
//!   an edge from the realm's global object instead (as WrapperCache.detach
//!   does for its entries).
//! - **The node's teardown under a live wrapper** (engine.
//!   platformObjectDestroyed: a forced realm end's coordinated teardown frees
//!   a tree whatever the counts say): the anchor lets go of the slot - the
//!   wrapper reaches no node from here - and the slot is Reset, the wrapper's
//!   reference released.
//! - **The walk** (the redesign's P5, design 4.4): a reachable wrapper's
//!   anchor, in the collection's atomic pause, traces its own slot and then
//!   asks the host which wrappers its node keeps (runtime.lifetime.traceTree,
//!   dom.wrapper_tracing: its host-including tree's and its node document's)
//!   - `traceAnchor`, v8_wrapper.cpp NodeAnchor::Trace. The anchors'
//!   registry walks the kept nodes' trees the same way (`traceKeeps`). Since
//!   P7 the walk alone keeps trees: node tracing's JS edges are gone, and a
//!   wrapper no binding code changed is droppable in a scavenge (P8).
//! - **The agent's end** (engine.releaseNodeWrappers, which the host calls
//!   before its last drain and its sweeps, and destroyAgent): every live
//!   wrapper the same way, so the host's drain frees the trees only wrappers
//!   held and its sweeps meet no node an anchor points at (design 4.9; lane
//!   wr2's dated note there). The registry itself ends with the isolate
//!   (v8_wrapper.cpp v8_Isolate_Dispose).

const std = @import("std");
const invariant = @import("invariant");
const dropping = @import("dropping");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const plain_node_wrap = @import("plain_node_wrap.zig");
const tombstones = @import("webidl").utils.tombstones;
const address_map = @import("infra").address_map;

const log = std.log.scoped(.node_wrappers);

/// -Dv8-wrapper-trace-check: the walk's oracle runs in every major collection's
/// weak processing (`checkWalk`).
const wrapper_trace_check = @import("adapter_options").wrapper_trace_check;

/// Whether a registry counts its live wrappers one by one (`Registry.live`),
/// for the check at the agent's end: Debug builds, which are the ones that
/// test. Any other build asks the engine for the number when somebody wants it
/// (`liveCount`), and pays nothing for it at a wrap.
pub const counts_live = @import("builtin").mode == .debug;

/// engine.NodeWrapperSlot on V8: one `v8::TracedReference<v8::Object>`, whose
/// one word this is, or what reads as one.
pub const NodeWrapperSlot = extern struct {
    /// The TracedReference's slot pointer (V8's `internal::Address*`, a
    /// TracedNode): null for a node with no wrapper in this agent. Written by
    /// V8 (v8_NodeWrapper_Attach, v8_NodeWrapper_End), and in Zig by
    /// `collected` - raw, in a collection's atomic pause, for a TracedNode V8
    /// frees itself there - and by young_nodes.zig, for a wrapper with no
    /// TracedNode: the word of its anchor that has its address.
    handle: ?*anyopaque = null,

    pub const empty: NodeWrapperSlot = .{};

    pub fn isEmpty(self: *const NodeWrapperSlot) bool {
        return self.handle == null;
    }
};

/// The slot's wrapper as the `Global<Object>*` every borrower holds - the
/// slot's own address, read as a Global is (v8_wrapper.cpp: a TracedReference
/// and a Global are both one IndirectHandleBase word, a young wrapper's slot is
/// as they are, and a borrower only reads it) - BORROWED, or null for an empty slot. Valid while the node
/// lives and the slot is not emptied: take a reference of your own (a Local,
/// a clone) before anything that can collect. Never disposed, armed or
/// tagged.
pub fn wrapperOf(slot: *NodeWrapperSlot) ?*ffi.Object {
    if (slot.isEmpty()) return null;
    return @ptrCast(slot);
}

/// The counted object (a NodeBase) behind `instance`, without a reference;
/// null for an instance that is not a node, or whose NodeBase is gone.
fn targetOf(instance: *runtime.Instance) ?*anyopaque {
    if (instance.vtable.counted == null) return null;
    // A node's NodeBase is at one offset in every node's State: read there,
    // for a slot that is live, not through Node's hook and its brand check -
    // 27 instructions of every node a member returned (lane bind621, GitHub
    // #621). What getNodeBase answers, and the zombie audit still hears of it.
    if (runtime.SlabAllocator.generationOf(instance) == runtime.SlabAllocator.dead_generation) return null;
    const node = @import("dom").node_base.ofLiveNode(instance) orelse return null;
    if (@import("builtin").mode == .debug) invariant.assert(@import("dom").instance_bridge.getNodeBaseUnaudited(@ptrCast(instance)) == node, @src());
    if (@import("dom").refcount_audit.on()) @import("dom").refcount_audit.checkRead(node, .get_node_base, @returnAddress());
    return node;
}

/// The instance whose counted object `target` is.
fn instanceOfTarget(target: *anyopaque) ?*runtime.Instance {
    const raw = @import("dom").instance_bridge.getInstance(@ptrCast(@alignCast(target))) orelse return null;
    return @ptrCast(@alignCast(raw));
}

/// The instance of the node whose wrapper slot `slot` is - a node wrapper's
/// unwrap after its anchor (design 4.3; the binding's node receivers,
/// v8_FunctionCallbackInfo_ThisNodeSlot).
///
/// Asked of the node itself and not through runtime.lifetime's hook (lane
/// bind621): a slot is a field of a node, and this is the unwrap every call on
/// a node makes.
pub inline fn instanceOfSlot(slot: *align(@alignOf(NodeWrapperSlot)) anyopaque) ?*runtime.Instance {
    return @import("dom").refcount.nodeOfWrapperSlot(@ptrCast(slot)).registeredInstance();
}

/// `instanceOfSlot` for v8_wrapper.cpp's generic unwraps (IsolateData::
/// node_wrapper_instance).
fn instanceOfSlotC(slot: ?*anyopaque) callconv(.c) ?*anyopaque {
    return instanceOfSlot(@alignCast(slot orelse return null));
}

/// `instance`'s node slot, or null when it is no node (or its NodeBase went).
pub fn slotOfInstance(instance: *runtime.Instance) ?*NodeWrapperSlot {
    return runtime.lifetime.slotOf(targetOf(instance) orelse return null);
}

/// Whether `instance`, a node, has a wrapper now (engine.hasWrapper).
pub fn hasWrapper(instance: *runtime.Instance) bool {
    const slot = slotOfInstance(instance) orelse return false;
    return !slot.isEmpty();
}

/// `instance`'s node wrapper, BORROWED (`wrapperOf`), or null.
pub fn wrapperOfInstance(instance: *runtime.Instance) ?*ffi.Object {
    return wrapperOf(slotOfInstance(instance) orelse return null);
}

/// The isolate of `instance`'s realm's agent - or, for a realm made with
/// none (a test's own ContextData), the isolate current on this thread,
/// whose registry its wraps used - or null.
fn isolateOfInstance(instance: *runtime.Instance) ?*ffi.Isolate {
    const agent = instance.ctx.agent orelse return ffi.v8_Isolate_GetCurrent();
    return @import("waiting_agent.zig").existingIsolate(agent);
}

/// A collected wrapper's reference, waiting for the drain: its counted
/// object, and the instance with the slab generation it had at the
/// collection - a forced teardown can free the node in between, and is then
/// recognised the way the wrapper cache's `releaseCounted` recognises one.
/// (runtime.lifetime.DeadWrapper: the record the owner of the counts is
/// handed at the end of a full collection's marking, `markedCallback`.)
const Released = runtime.lifetime.DeadWrapper;

/// The slots of the node wrappers a young collection drops, in the order it
/// finds them: v8_wrapper.cpp puts each there (CraneDroppedSlots;
/// NodeWrapperRootsHandler::ResetRoot), and their nodes are asked together
/// at its end (`judgeDropped`). Empty, and without a block, outside one.
pub const DroppedSlots = extern struct {
    /// Where the next one goes, unless that is the `end`.
    next: ?[*]*NodeWrapperSlot = null,
    end: ?[*]*NodeWrapperSlot = null,
    /// OWNED: from here to `end`.
    first: ?[*]*NodeWrapperSlot = null,

    fn block(self: *const DroppedSlots) []*NodeWrapperSlot {
        const first = self.first orelse return &.{};
        return first[0 .. (@intFromPtr(self.end) - @intFromPtr(first)) / @sizeOf(*NodeWrapperSlot)];
    }

    fn taken(self: *const DroppedSlots) []*NodeWrapperSlot {
        const first = self.first orelse return &.{};
        return first[0 .. (@intFromPtr(self.next) - @intFromPtr(first)) / @sizeOf(*NodeWrapperSlot)];
    }
};

/// The least capacity that `Registry.released` has behind a drain, and the most: half a megabyte (`Registry.shrinkReleased`).
const released_floor = 64;
const most_kept_released = 512 * 1024 / @sizeOf(Released);

/// How many bytes of room the lists of an agent have when it is worth a turn of a resting loop to give them back (`hasRoomToGive`).
const room_to_give = 64 * 1024;

/// The nodes that something on its way will touch, by instance: an agent's, in its
/// registry, or with what it waits with for as long as it has no isolate
/// (waiting_agent.Waiting), of which the registry takes them over (`takeKeeps`). A key
/// is an address, asked with its generation: a node that went is not held by it.
pub const Keeps = struct {
    map: address_map.AddressHashMapUnmanaged(*runtime.Instance, Keep) = .empty,
    /// Bounds the map's tombstones: every keep ends with a removal.
    guard: tombstones.TombstoneGuard = .{},

    /// One more keep of `instance`: how many it has now.
    fn add(self: *Keeps, allocator: std.mem.Allocator, instance: *runtime.Instance) error{OutOfMemory}!*Keep {
        const generation = runtime.SlabAllocator.generationOf(instance);
        self.guard.beforeInsert(&self.map);
        const gop = try self.map.getOrPut(allocator, instance);
        if (!gop.found_existing or gop.value_ptr.generation != generation) {
            // A keep a freed node left at a reissued address: its root goes.
            if (gop.found_existing) if (gop.value_ptr.root) |root| ffi.v8_NodeWrapper_Unroot(root);
            gop.value_ptr.* = .{ .generation = generation };
        }
        gop.value_ptr.count +|= 1;
        return gop.value_ptr;
    }

    /// One keep of `instance` ends.
    fn end(self: *Keeps, instance: *runtime.Instance) void {
        const entry = self.map.getPtr(instance) orelse return unmatchedRelease(instance);
        if (entry.generation != runtime.SlabAllocator.generationOf(instance)) {
            if (entry.root) |root| ffi.v8_NodeWrapper_Unroot(root);
            if (self.map.remove(instance)) self.guard.noteRemoval(&self.map);
            return;
        }
        if (entry.count == 0) return unmatchedRelease(instance);
        entry.count -= 1;
        if (entry.count != 0) return;
        if (entry.root) |root| ffi.v8_NodeWrapper_Unroot(root);
        // A detached realm's kept node: its retained store's edge goes with the
        // last keep, as a root does in an attached realm (wrapper_cache
        // syncEntry; lane keepaudit1, queue 245) - a node an element task held
        // past its frame's detach is collectable again once that task is
        // dropped.
        if (entry.retained) withdrawRetained(instance);
        if (self.map.remove(instance)) self.guard.noteRemoval(&self.map);
    }

    pub fn deinit(self: *Keeps, allocator: std.mem.Allocator) void {
        self.map.deinit(allocator);
        self.* = .{};
    }
};

/// A node's pending-activity keeps (engine.keepPlatformObjectAlive), counted.
const Keep = struct {
    /// The instance's slab generation when the keep was taken: an entry left
    /// by a freed node at a reissued address is not the newcomer's.
    generation: u64,
    count: u32 = 0,
    /// The traced root holding the wrapper's anchor (v8_NodeWrapper_Root),
    /// OWNED, or null - no wrapper, or one kept by its detached realm.
    root: ?*anyopaque = null,
    /// Kept by an edge from its detached realm's global object instead, until
    /// the last keep ends (`release` withdraws it).
    retained: bool = false,
};

/// One agent's node wrappers: the releases waiting for the drain, the keep
/// table, the count of live wrappers. OWNED by the isolate's record
/// (v8_wrapper.cpp IsolateData::node_wrappers), made on its first node wrap
/// or keep - with its anchors' registry on the agent's C++ heap; used on the
/// agent's thread only.
pub const Registry = struct {
    isolate: *ffi.Isolate,
    /// The agent's allocator (its Browser's heap allocator).
    allocator: std.mem.Allocator,
    /// Wrappers whose anchor holds their slot now, in the builds that count
    /// them (`counts_live`).
    live: usize = 0,
    /// Wrappers a collection dropped whose reference went there and then
    /// (plain_node_wrap.zig `dropped`, `letStandingGo`), cumulative (tests:
    /// counted in Debug builds alone).
    left_in_place: u64 = 0,
    released: std.ArrayListUnmanaged(Released) = .empty,
    /// The most that waited in it since a drain last left it empty, and how many the next collection is likely to write: as many as the last,
    /// or an eighth less than before (`shrinkReleased`).
    most_released: usize = 0,
    released_need: usize = 0,
    /// The wrappers that no collection has seen, which have no handle of V8's.
    young: @import("young_nodes.zig").Young = .{},
    /// The young collection's under way (v8_Isolate_SetDroppedSlots).
    dropped_slots: DroppedSlots = .{},
    /// How many the last young collection dropped: what the next one's block
    /// is made for.
    last_dropped: usize = 0,
    /// How many wrappers the young collections since the last safe point (`collectionOver`) found dead whose nodes something else
    /// held: the reference went where it was found. Each may be an element that was sent an event, which ends later than this.
    dropped_in_place: usize = 0,
    /// Inside a full collection's atomic pause, from its marking (the
    /// anchors' registry's Trace, `traceKeeps`) to the end of its weak
    /// processing (`markedCallback`): how long `released` was when marking
    /// reached the registry. The entries from there on are the wrappers
    /// THIS collection's marking found dead; the ones before it were
    /// recorded by an earlier young collection (or an earlier full one)
    /// and wait for a drain. Null outside that window.
    marking_from: ?usize = null,
    keeps: Keeps = .{},
    /// The agent's teardown holds (engine.deferTeardowns), BORROWED from its
    /// record until the agent's end; null for an isolate createAgent did not
    /// make.
    holds: ?*const @import("wrapper_cache.zig").TeardownHolds = null,
    /// The agent will run no more script (engine.releaseNodeWrappers): no
    /// node is wrapped from here on.
    ended: bool = false,
    /// The agent's realms whose nodes are wrapped the short way
    /// (plain_node_wrap.zig Table), linked through them: BORROWED of their
    /// caches, each taking its own out. None once `ended` is set.
    open_tables: ?*plain_node_wrap.Table = null,
    /// Releases a collection could not record (no memory): references kept,
    /// so those trees are freed only at the agent's end. Diagnostics.
    lost_releases: u64 = 0,
    /// How many of `released`, from its start, a callback's safe point
    /// judged OLD (`releaseFresh`): made before the outermost callback on
    /// the stack, they wait for the drain and are not looked at again -
    /// every later callback began later still. A drain empties the list and
    /// resets it; anything else that reorders the list resets it to 0 (look
    /// again).
    judged_old: usize = 0,
    /// How many waited for the end of a callback when that was last told to the figure, and what was predicted then (`tellWaiting`).
    waited: struct { count: usize = 0, bytes: usize = 0 } = .{},
    /// How many of `released`, from its start, the step that last let go of
    /// some of it left (`letGoOf`): more now, and a collection has found
    /// those after them since.
    left_by_step: usize = 0,
    /// A safe point came while a walk held the agent's teardowns, and let go
    /// of nothing: the walk's last resume does (`drainOf`).
    held_back: bool = false,
    /// What the last look inside a callback found (`judgeFresh`), good for the
    /// same callback's next return while the list is as its step left it.
    judged: Judged = .{},
    /// A fresh release is on the stack (`releaseFresh`): a binding's return
    /// beneath it releases nothing.
    releasing_fresh: bool = false,
    /// Releases run at a callback's safe point, cumulative (diagnostics,
    /// tests).
    fresh_released: u64 = 0,
    /// The walk's per-collection set of tree roots already walked
    /// (engine.traceVisitOnce): filled in a collection's atomic pause, emptied
    /// at the end of its marking (`markedCallback`), its capacity kept.
    visited: std.AutoHashMapUnmanaged(usize, void) = .empty,
    /// The two keys `visited` was asked about last - in front of its hash.
    /// Two, because a node's walk asks about two trees in turn: its own and
    /// its document's (design R4c). Zero when `visited` is empty.
    last_visited: [2]usize = .{ 0, 0 },
    /// -Dv8-wrapper-trace-check: the slots the walk named in this collection.
    traced: std.AutoHashMapUnmanaged(usize, void) = .empty,
    /// No walk was installed for a trace this collection (a test's override
    /// removed it): the oracle has nothing to check then.
    walk_absent: bool = false,
    /// Anchors and keeps whose walk ran, cumulative (diagnostics, tests).
    walks: u64 = 0,
    /// Look-ups in `visited`, cumulative (diagnostics, tests).
    visit_lookups: u64 = 0,
    /// Holder anchors whose holder's nodes were traced, cumulative
    /// (diagnostics, tests; the redesign's P6).
    holder_traces: u64 = 0,
    /// The oracle's findings, cumulative (-Dv8-wrapper-trace-check).
    trace_check_failures: u64 = 0,
    /// Debug: a walk is running (inside the collector): no wrap may start.
    in_walk: bool = false,
    /// The agent's isolated worlds (protocol_worlds.AgentWorlds), BORROWED
    /// from its record from its first world realm until its end: the walk
    /// keeps every world's wrapper of a node it names (`traceNodeWrapper`).
    /// Null - the walk asks nothing more - while the agent has no world.
    worlds: ?*const @import("protocol_worlds.zig").AgentWorlds = null,

    /// The dead wrapper's reference on `target`, `instance`'s counted object,
    /// waits for the agent's safe point (`drain`). Inside a collection.
    pub fn record(self: *Registry, target: *anyopaque, instance: *runtime.Instance) void {
        const len = self.released.items.len;
        if (len == self.released.capacity) {
            @branchHint(.unlikely);
            self.expectDropped(@max(released_floor, len / 2, self.released_need -| len));
            if (len == self.released.capacity) {
                self.lost_releases += 1;
                return;
            }
        }
        self.released.appendAssumeCapacity(.{
            .target = target,
            .instance = instance,
            .generation = runtime.SlabAllocator.generationOf(instance),
        });
    }

    /// Room in `released` for `more`. A list that grows by itself copies itself at each step, and Zig fills each block it
    /// gets and each it gives back: 200 bytes of memory were written for each of these 24, for a hundred thousand of them a
    /// collection. Here the block is written by who has something to write, and what is never written holds no memory. A young collection
    /// knows how many there will be.
    pub fn expectDropped(self: *Registry, more: usize) void {
        const len = self.released.items.len;
        if (self.released.capacity - len >= more) return;
        const block = rawSlice(Released, self.allocator, len + more) orelse return;
        @memcpy(block[0..len], self.released.items);
        freeRaw(Released, self.allocator, self.released.allocatedSlice());
        self.released = .fromOwnedSlice(block);
        self.released.items.len = len;
    }

    /// The young collection under way has found what is dead (`dropped_slots`): each one's reference goes in place, or waits
    /// in `released` for the agent's safe point. No V8 call: the collection's callback is on the stack.
    fn judgeDropped(self: *Registry) void {
        const dropped = self.dropped_slots;
        self.dropped_slots = .{};
        const block = dropped.block();
        const slots = dropped.taken();
        self.last_dropped = slots.len;
        self.expectDropped(slots.len);
        const before = self.released.items.len;
        for (slots, 0..) |slot, i| {
            // The nodes, and then their Instances, whose addresses the nodes say: each was last touched when it was made, tens
            // of thousands of nodes ago.
            if (slots.len - i > 16) plain_node_wrap.expectNode(slots[i + 16]);
            if (slots.len - i > 8) plain_node_wrap.expectInstance(slots[i + 8]);
            plain_node_wrap.judge(self, slot);
        }
        self.dropped_in_place += slots.len -| (self.released.items.len - before);
        freeRaw(*NodeWrapperSlot, self.allocator, block);
    }

    /// Of what a full collection recorded from `from` on, the references on nodes that stand in a document go in place, as a
    /// young collection's do (`judgeDropped`): what waits for the drain, a step at a time, is what ends something. Not where they
    /// are recorded (`collected`): the trees that die are counted by all of them (dom.dying_trees). And not one on a node of a
    /// detached tree that another holds: that may be a list of it that this collection found dead too, whose reference the drain
    /// lets go of first, and then this one is the last (dom.refcount_teardown.releaseDead). No V8 call, no free.
    fn letStandingGo(self: *Registry, from: usize) void {
        const items = self.released.items;
        self.most_released = @max(self.most_released, items.len);
        var to = from;
        for (items[from..], from..) |released, i| {
            if (items.len - i > 8) @prefetch(items[i + 8].target, .{ .rw = .write });
            const is_there = runtime.SlabAllocator.generationOf(released.instance) == released.generation and !runtime.instance_lifecycle.isCleanupStarted(released.instance);
            const node: *@import("dom").NodeBase = @ptrCast(@alignCast(released.target));
            if (is_there and node.is_connected and @import("dom").refcount.wrapperLeaves(node)) {
                if (counts_live) self.left_in_place += 1;
                continue;
            }
            items[to] = released;
            to += 1;
        }
        dropping.from(&self.released, to);
    }

    /// `record`, when the list has room for one more; false, and nothing done, when it has none.
    pub inline fn recordInRoom(self: *Registry, target: *anyopaque, instance: *runtime.Instance) bool {
        const at = self.released.items.len;
        if (at == self.released.capacity) return false;
        self.released.items.len = at + 1;
        self.released.items.ptr[at] = .{
            .target = target,
            .instance = instance,
            .generation = runtime.SlabAllocator.generationOf(instance),
        };
        return true;
    }

    /// Where what the collections recorded is let go of.
    const At = enum {
        /// The agent's own safe point, where its queue of dead trees frees too: between tasks, or at a collection somebody asked for.
        safe_point,
        /// The same, and script goes on after it, outside any callback.
        in_script,
        /// A return into a callback's script (`releaseFresh`).
        callback,
        /// A walk's last resume, whose caller may still use what the walk found: nothing is freed.
        walks_end,
    };

    /// Release what the collections recorded - unless a walk holds the
    /// agent's teardowns: its last resume drains (`drainOf`). A node nothing
    /// holds any more may be freed on the way (runtime.lifetime.releaseDead).
    ///
    /// `in_script` a step of it goes, and the answer is whether others wait
    /// for the next: the dead are freed as the page makes its next nodes,
    /// which are written where they were (dom.refcount_teardown.releaseDead).
    /// What the steps after an earlier collection did not reach goes first,
    /// all of it: no more than one collection's dead ever wait.
    fn drain(self: *Registry, at: At) bool {
        if (self.ended or self.isHeldBack()) return false;
        self.held_back = false;
        const queue = if (at == .walks_end) null else if (@import("isolate_templates.zig").getTemplateStorage(self.isolate)) |storage| storage.deferred_teardown else null;
        if (at == .in_script and self.left_by_step != 0 and self.left_by_step < self.released.items.len) {
            while (self.left_by_step != 0) _ = self.letGoOf(0, self.left_by_step, queue, .safe_point);
            @import("external_memory.zig").releasesDone(self.isolate);
        }
        while (self.released.items.len != 0) {
            if (!self.letGoOf(0, self.released.items.len, queue, at)) continue;
            // Every callback from here on begins later than what waits was made.
            self.judged_old = self.released.items.len;
            @import("external_memory.zig").collectionOver(self.isolate, self);
            return true;
        }
        self.judged_old = 0;
        self.waited = .{};
        self.shrinkReleased();
        @import("external_memory.zig").collectionOver(self.isolate, self);
        // Every recorded reference is released: what a collection's end of
        // marking predicted dead has been queued by now, or lived.
        @import("external_memory.zig").releasesDone(self.isolate);
        return false;
    }

    /// A walk holds the agent's teardowns, and lets go at its last resume of what would have gone now.
    fn isHeldBack(self: *Registry) bool {
        const holds = self.holds orelse return false;
        if (holds.count == 0) return false;
        self.held_back = true;
        return true;
    }

    /// How many nodes the dead objects whose finalizers wait may still be the last to have, at most: an event that was sent to a
    /// dead node ends after the wrapper's reference where the slice of finalizers had no time for it
    /// (gc.DeferredTeardown.takeLastHold).
    pub fn stillToEnd(self: *const Registry) usize {
        if (self.released.items.len == 0 and self.dropped_in_place == 0) return 0;
        return @min(self.released.items.len + self.dropped_in_place, ffi.v8_Isolate_FinalizersWaiting(self.isolate));
    }

    /// The releases from `from` on, up to `until`, go: those that only count
    /// together, by the owner of the counts, and then one by itself where it
    /// left one. The caller takes the list afresh after that one: its release
    /// can run what wraps and collects, whose weak processing appends here.
    /// Whether it was a step, and those that are left wait for the next.
    fn letGoOf(self: *Registry, from: usize, until: usize, queue: ?*runtime.gc.DeferredTeardown, at: At) bool {
        self.most_released = @max(self.most_released, self.released.items.len);
        const went = runtime.lifetime.releaseDead(self.released.items[from..until], &.{
            .queue = queue,
            .in_callback = at == .callback,
            .in_script = at == .in_script,
            .of = until,
            .goes_on = until <= self.left_by_step,
            .leaves_some = from != 0,
            .still_to_end = if (queue != null) self.stillToEnd() else 0,
        });
        self.left_by_step = until - went.count;
        self.takeOut(self.left_by_step, went.count);
        if (went.waits or self.left_by_step == from) return went.waits;
        self.left_by_step -= 1;
        const released = self.released.items[self.left_by_step];
        self.takeOut(self.left_by_step, 1);
        releaseOne(released);
        return false;
    }

    /// `count` of `released`, from `at` on, went: those after them take their places.
    fn takeOut(self: *Registry, at: usize, count: usize) void {
        const items = self.released.items;
        std.mem.copyForwards(Released, items[at..], items[at + count ..]);
        dropping.from(&self.released, items.len - count);
    }

    /// THE SAFE POINT INSIDE A CALLBACK for the recorded releases (lane
    /// mem1): a binding returned into the script of the innermost callback
    /// invocation, which began at `innermost` on the agent's callback clock
    /// (the outermost on the stack at `outermost`). A release whose node
    /// was made inside that invocation - its slab generation, recorded by
    /// the collection, at or above the invocation's entry
    /// (DeferredTeardown.freshSerialOf) - runs here: the frames below the
    /// invocation were suspended before the node existed, so none holds it,
    /// the argument by which the invocation's fresh finalizers run here too
    /// (finalizer_safe_point.zig). They go together, as at any safe point
    /// (GitHub #680): a node by itself, or a tree made inside the invocation,
    /// is freed there and then, and leaves its storage to its document's next
    /// ones; any other tree a release leaves with no hold is QUEUED
    /// (dom.refcount_teardown.settle) and freed by the queue's rules
    /// (DeferredTeardown.runFreshTrees). One made inside an outer
    /// invocation waits for script to be back there (its stamp in
    /// `waiting`); anything older waits for the drain (`judged_old`).
    ///
    /// Before this, every recorded release waited for depth zero, and a
    /// garbage tree whose nodes script had wrapped stayed whole for the
    /// rest of the callback: 3,000 delete-joins in one timer callback
    /// peaked at 1.9x the same joins spread over callbacks
    /// (tests/html/perf1_garbage_weight_test).
    ///
    /// Not here, and not done (the queue owes the look again): a
    /// collection's marking window is open (`marking_from`: its end of
    /// marking reads the list from that index), a walk holds the agent's
    /// teardowns (its last resume drains), or a fresh release is already on
    /// the stack. Nothing at all once the registry has ended. The caller
    /// has checked the engine's own rules (no finalizer running, no
    /// exception pending: v8_Isolate_RunFreshFinalizers answered done).
    pub fn releaseFresh(self: *Registry, queue: *runtime.gc.DeferredTeardown, innermost: u32, outermost: u32) runtime.gc.DeferredTeardown.FinalizerSteps.Fresh {
        if (self.ended) return .{ .done = true, .waiting = 0 };
        if (self.marking_from != null or self.releasing_fresh or self.isHeldBack()) return .{ .done = false, .waiting = 0 };
        self.releasing_fresh = true;
        defer self.releasing_fresh = false;
        if (!self.judged.stands(self, innermost)) self.judgeFresh(queue, innermost, outermost);
        var room: usize = most_in_callback;
        while (room != 0 and self.judged.fresh < self.released.items.len) {
            const before = self.released.items.len;
            const waits = self.letGoOf(before - @min(before - self.judged.fresh, room), before, queue, .callback);
            self.fresh_released += before - self.left_by_step;
            if (waits) break;
            room -= before - self.left_by_step;
            // One that went by itself collected, and there are others in the list.
            if (self.released.items.len != self.left_by_step) self.judgeFresh(queue, innermost, outermost);
        }
        // What is left of them waits for the next return here, or for the callback around this one if there is none; what of the
        // collection's still stands is told to the engine after the last.
        if (self.judged.fresh < self.released.items.len) return .{ .done = true, .waiting = innermost, .more = true };
        self.tellWaiting();
        @import("external_memory.zig").collectionOver(self.isolate, self);
        return .{ .done = true, .waiting = self.judged.waiting };
    }

    /// Those that wait for the end of a callback are as dead as those that went just now, and are none of what the engine is told is
    /// alive (gc.ExternalMemory.waits). A look at some of them says about what they hold, when a collection has found more. Those that
    /// went were paid for with what had been predicted of these, which is predicted again.
    fn tellWaiting(self: *Registry) void {
        const count = self.released.items.len;
        if (count == 0) {
            self.waited = .{};
            return;
        }
        var bytes = self.waited.bytes;
        if (count != self.waited.count) {
            const now = runtime.lifetime.weigh(self.released.items);
            bytes = if (count > self.waited.count) @max(bytes, now) else now;
        }
        self.waited = .{ .count = count, .bytes = @import("external_memory.zig").stillToGo(self.isolate, bytes) };
    }

    /// What a return into a callback's script lets go of at most, as the queue of dead trees frees at one (DeferredTeardown.
    /// small_slice), and as many nodes below them (dom.refcount_teardown.releaseDead): a callback that dropped a hundred
    /// thousand nodes does not stop for all of them in one place.
    pub const most_in_callback = runtime.gc.DeferredTeardown.small_slice;

    const Judged = struct {
        /// Where those begin that the callback which was under way made.
        fresh: usize = 0,
        /// The newest stamp of what waits for a callback around it; 0 for none.
        waiting: u32 = 0,
        /// When that callback began, on the agent's clock; 0 for none.
        callback: u32 = 0,

        fn stands(self: *const Judged, registry: *const Registry, innermost: u32) bool {
            const len = registry.released.items.len;
            return self.callback == innermost and len == registry.left_by_step and self.fresh < len;
        }
    };

    /// Puts what the callback under way made last in the list, from `Judged.fresh`
    /// on, after what waits for a callback around it, and that after the OLD
    /// (`judged_old`).
    fn judgeFresh(self: *Registry, queue: *const runtime.gc.DeferredTeardown, innermost: u32, outermost: u32) void {
        const items = self.released.items;
        var fresh = items.len;
        self.judged_old = @min(self.judged_old, fresh);
        // As a rule that is all a collection found inside a callback: they are asked, and stay where they are. They are one Browser's, so
        // since when its objects are the callback's is asked once.
        if (fresh != self.judged_old) if (queue.madeSince(items[fresh - 1].instance)) |since| {
            while (fresh != self.judged_old and items[fresh - 1].generation >= since) fresh -= 1;
        };
        var waiting: u32 = 0;
        var at = self.judged_old;
        while (at < fresh) {
            const released = items[at];
            const stamp = queue.freshSerialOf(runtime.SlabAllocator.ownerOf(released.instance), released.generation);
            if (stamp != 0 and stamp >= innermost) {
                fresh -= 1;
                std.mem.swap(Released, &items[at], &items[fresh]);
                continue;
            }
            if (stamp != 0 and stamp >= outermost) {
                waiting = @max(waiting, stamp);
            } else {
                // OLD: into the judged prefix. What it trades places with
                // was judged waiting in this pass (the entries between are).
                std.mem.swap(Released, &items[at], &items[self.judged_old]);
                self.judged_old += 1;
            }
            at += 1;
        }
        self.judged = .{ .fresh = fresh, .waiting = waiting, .callback = innermost };
    }

    /// The list that a drain emptied keeps its room, so that the next collection writes where this one did: with none, as it was until GitHub
    /// #1417, its pages came from the system at each collection and went back behind it. As much as the page's collections need, and not the
    /// high water, 24 bytes for each of the most wrappers that one collection ever found (design 7 P4); some find little between two that find
    /// much, so a need is forgotten slowly. When the agent rests, all of it goes (`giveRoomBack`).
    ///
    /// Not a long one (`most_kept_released`). A page that makes three hundred thousand nodes from one full collection to the next has eight
    /// megabytes of them, which are in use from that collection to the agent's next safe point, and would be held until the next. So they go,
    /// and the next list is asked for in one piece as long as this one was (`record`), and not a block for each step in which it grows.
    fn shrinkReleased(self: *Registry) void {
        if (self.released.items.len != 0) return;
        self.released_need = @max(self.most_released, self.released_need - self.released_need / 8);
        self.most_released = 0;
        const room = if (self.released_need > most_kept_released) released_floor else @max(released_floor, self.released_need);
        if (self.released.capacity <= room * 4) return;
        self.setReleasedRoom(room);
    }

    /// `released`, which is empty, has room for `room`.
    fn setReleasedRoom(self: *Registry, room: usize) void {
        freeRaw(Released, self.allocator, self.released.allocatedSlice());
        self.released = .empty;
        // (Its pages are the system's until something is written there: `expectDropped`.)
        const block = rawSlice(Released, self.allocator, room) orelse return;
        self.released = .fromOwnedSlice(block);
        self.released.items.len = 0;
    }

    /// Whether the lists of an agent that rests have room that is worth it.
    pub fn hasRoomToGive(self: *const Registry) bool {
        const released = if (self.released.items.len == 0) self.released.capacity else 0;
        return released * @sizeOf(Released) + self.young.roomToGive() >= room_to_give;
    }

    /// The agent rests, or memory is short: its lists have no more room than what is in them needs, until a collection has more to write.
    pub fn giveRoomBack(self: *Registry) void {
        self.released_need = 0;
        if (self.released.items.len == 0 and self.released.capacity > released_floor) self.setReleasedRoom(released_floor);
        self.young.giveRoomBack(self.allocator);
    }

    /// Every node wrapper's reference goes, its anchor's slot cleared and the
    /// slot emptied - the recorded releases first, and every keep's root
    /// (design 4.9 steps 2-3). No node is wrapped again (`ended`), so one
    /// pass ends every wrapper.
    fn releaseAll(self: *Registry) void {
        self.judged_old = 0;
        while (self.released.pop()) |released| releaseOne(released);
        var keeps = self.keeps.map.valueIterator();
        while (keeps.next()) |entry| {
            if (entry.root) |root| ffi.v8_NodeWrapper_Unroot(root);
            entry.root = null;
        }
        self.young.apart();
        ffi.v8_NodeWrappers_EndAll(self.isolate, self, &endedCallback);
        self.young.ended();
        while (self.released.pop()) |released| releaseOne(released);
        @import("external_memory.zig").releasesDone(self.isolate);
        if (counts_live and self.live != 0) log.err("{d} node wrapper(s) still live after the agent's end", .{self.live});
    }

    fn deinit(self: *Registry) void {
        self.young.deinit(self.allocator);
        freeRaw(Released, self.allocator, self.released.allocatedSlice());
        self.released = .empty;
        self.keeps.deinit(self.allocator);
        self.visited.deinit(self.allocator);
        self.traced.deinit(self.allocator);
        self.* = undefined;
    }

    /// The live keep of `instance`, or null.
    fn liveKeep(self: *Registry, instance: *runtime.Instance) ?*Keep {
        const entry = self.keeps.map.getPtr(instance) orelse return null;
        if (entry.generation != runtime.SlabAllocator.generationOf(instance) or entry.count == 0) return null;
        return entry;
    }
};

/// `n` of `T`, unwritten and unfilled (std.mem.Allocator.alloc fills what it answers, and `free` what it takes, in a build with
/// safety on). Null without memory. For `freeRaw`.
pub fn rawSlice(comptime T: type, allocator: std.mem.Allocator, n: usize) ?[]T {
    const bytes = std.math.mul(usize, n, @sizeOf(T)) catch return null;
    const block = allocator.rawAlloc(bytes, .of(T), @returnAddress()) orelse return null;
    return @as([*]T, @ptrCast(@alignCast(block)))[0..n];
}

pub fn freeRaw(comptime T: type, allocator: std.mem.Allocator, block: []T) void {
    if (block.len != 0) allocator.rawFree(std.mem.sliceAsBytes(block), .of(T), @returnAddress());
}

/// v8_wrapper.cpp: the young collection under way drops its first node wrapper, or more than there is room for. Without memory
/// each is asked where V8 finds it (`plain_node_wrap.dropped`).
fn makeRoomForDropped(raw_registry: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    const dropped = &registry.dropped_slots;
    const before = dropped.block();
    const taken = dropped.taken();
    const room = @max(released_floor, registry.last_dropped + registry.last_dropped / 8, before.len * 2);
    const block = rawSlice(*NodeWrapperSlot, registry.allocator, room) orelse return;
    @memcpy(block[0..taken.len], taken);
    freeRaw(*NodeWrapperSlot, registry.allocator, before);
    dropped.* = .{ .next = block.ptr + taken.len, .end = block.ptr + block.len, .first = block.ptr };
}

fn judgeCallback(raw_registry: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    registry.judgeDropped();
}

/// A collected or ended wrapper's reference goes - only while its node is
/// still the one it was taken on (`released.generation`) and its teardown
/// has not begun (that teardown let it go or forgot it). It only counts: a
/// tree the release leaves with no hold is queued by the counts
/// (dom.refcount_teardown), whatever realm it is of and whether that realm
/// still lives (refcount step 7b).
fn releaseOne(released: Released) void {
    if (runtime.SlabAllocator.generationOf(released.instance) != released.generation or
        runtime.instance_lifecycle.isCleanupStarted(released.instance))
    {
        runtime.lifetime.wrapperForgotten();
        return;
    }
    // No wrapper since ([wrap_tracking]): nothing in script reaches the node
    // now, so its teardown may return its storage.
    if (runtime.lifetime.slotOf(released.target).isEmpty()) runtime.instance_lifecycle.markWrapperGone(released.instance);
    runtime.lifetime.wrapperReleased(released.target);
}

/// A live wrapper ended outside a collection (its slot emptied by the
/// caller): no wrapper reaches the node now, and the wrapper's reference
/// goes.
fn endReference(target: *anyopaque) void {
    if (instanceOfTarget(target)) |instance| runtime.instance_lifecycle.markWrapperGone(instance);
    runtime.lifetime.wrapperReleased(target);
}

/// `isolate`'s registry, or null before its first node wrap or keep.
pub fn registryOf(isolate: *ffi.Isolate) ?*Registry {
    const raw = ffi.v8_Isolate_NodeWrappers(isolate) orelse return null;
    return @ptrCast(@alignCast(raw));
}

/// `isolate`'s registry, made (and handed to its record, with its anchors'
/// registry on the agent's C++ heap) on first use.
fn ensureRegistry(isolate: *ffi.Isolate) error{ OutOfMemory, NoIsolateRecord }!*Registry {
    if (registryOf(isolate)) |registry| return registry;
    const alloc = @import("protocol_agents.zig").allocatorOf(isolate);
    const registry = try alloc.create(Registry);
    errdefer alloc.destroy(registry);
    return install(isolate, registry, alloc);
}

/// The isolate that an agent waited for is there, with no wrapper in it: its registry, in
/// `room`, which is the agent's allocator's, has the keeps from here on that were counted
/// until now.
pub fn takeKeeps(isolate: *ffi.Isolate, room: *Registry, allocator: std.mem.Allocator, keeps: *Keeps) void {
    const registry = install(isolate, room, allocator) catch |err| invariant.unexpected(err, @src());
    registry.keeps = keeps.*;
    keeps.* = .{};
}

fn install(isolate: *ffi.Isolate, registry: *Registry, alloc: std.mem.Allocator) error{NoIsolateRecord}!*Registry {
    const protocol_agents = @import("protocol_agents.zig");
    registry.* = .{ .isolate = isolate, .allocator = alloc, .holds = protocol_agents.teardownHoldsOf(isolate) };
    if (!ffi.v8_Isolate_SetNodeWrappers(isolate, registry, &collected, &plain_node_wrap.dropped, &drainCallback, &endCallback, &instanceOfSlotC)) return error.NoIsolateRecord;
    ffi.v8_Isolate_SetDroppedSlots(isolate, &registry.dropped_slots, &makeRoomForDropped, &judgeCallback);
    registry.young.install(registry);
    _ = ffi.v8_Isolate_SetNodeWrapperTracing(isolate, &traceAnchor, &traceKeeps, &markedCallback, if (wrapper_trace_check) &checkWalk else null, &traceHolder);
    return registry;
}

/// A node wrapper's anchor was found dead in a collection's atomic pause
/// (v8_wrapper.cpp NodeWrapperRegistry::ProcessWeak): its slot is written
/// empty - raw, V8 frees the unmarked TracedNode itself in the same pause
/// (TracedHandles::ResetDeadNodes; a Reset would free it twice) - and the
/// release recorded. No V8 call, no count change, no free.
fn collected(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry.?));
    const slot: *NodeWrapperSlot = @ptrCast(@alignCast(raw_slot.?));
    const target = runtime.lifetime.targetOfSlot(slot);
    slot.* = .empty;
    if (counts_live) registry.live -= 1;
    // The node is alive: its wrapper's reference holds it, and a teardown
    // under a live wrapper clears the anchor's slot first.
    if (instanceOfTarget(target)) |instance| {
        // No engine object reaches the node from here ([wrap_tracking]; a
        // slab bit, no allocation): a teardown that runs before the drain
        // returns its storage itself, and a wrap meanwhile clears it.
        runtime.instance_lifecycle.markWrapperGone(instance);
        registry.record(target, instance);
    } else registry.lost_releases += 1;
}

/// The agent's end told the registry a wrapper ended (v8_NodeWrappers_EndAll:
/// its anchor let go of the slot, which is Reset): its reference goes.
fn endedCallback(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry.?));
    const slot: *NodeWrapperSlot = @ptrCast(@alignCast(raw_slot.?));
    if (counts_live) registry.live -= 1;
    endReference(runtime.lifetime.targetOfSlot(slot));
}

/// The agent's safe point after a collection (v8_wrapper.cpp
/// `runQueuedFinalizers` -> `drainNodeWrappers`): the agent's drain, or
/// `in_script` a step of it. Whether more is left for another.
fn drainCallback(raw_registry: ?*anyopaque, in_script: bool) callconv(.c) bool {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry.?));
    return registry.drain(if (in_script) .in_script else .safe_point);
}

/// The registry's end, at the start of v8_Isolate_Dispose (the isolate and
/// its record still alive): whatever is still wrapped ends, then its memory.
/// The record unroots the anchors' registry after this.
fn endCallback(raw_registry: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry.?));
    const alloc = registry.allocator;
    registry.ended = true;
    plain_node_wrap.Table.closeAllOf(registry);
    registry.releaseAll();
    registry.deinit();
    alloc.destroy(registry);
}

/// `isolate`'s drain, after a walk's last resume (engine.resumeTeardowns): of
/// what a safe point would have let go of while the walk held it. Nothing
/// else: walks are many, an insertion's and a style pass's among them, and
/// what waits for a safe point goes better there (`drain`).
pub fn drainOf(isolate: *ffi.Isolate) void {
    const registry = registryOf(isolate) orelse return;
    if (registry.held_back) _ = registry.drain(.walks_end);
}

/// A wrap `adopt` made, held strongly by the binding's box until `arm`.
pub const Adopted = struct {
    /// The slot's handle (`wrapperOf`), BORROWED.
    handle: *ffi.Object,
    /// The binding's fresh Global for the wrapper: the strong hold until
    /// `arm`, which disposes it.
    box: *ffi.Object,
};

/// The wrap of `instance`, a node (WrapperCache.set), design 4.2: the
/// wrapper's reference first (step 1), then - `box`'s object being the
/// wrapper, made from the interface's template with no internal field (step
/// 2) - its anchor, the Wrap, the node's slot and the anchor registry
/// (v8_NodeWrapper_Attach, steps 3-6). `box` keeps holding the wrapper
/// strongly until `arm`, so what the caller does between - the edges traced
/// from the node before script saw it, which allocate - cannot take it. On an
/// error
/// nothing was taken and `box` is the caller's as before.
pub fn adopt(isolate: *ffi.Isolate, instance: *runtime.Instance, box: *ffi.Object) error{ OutOfMemory, NoIsolateRecord, AgentEnded, NotANode, AlreadyWrapped, NotAnApiObject }!Adopted {
    const registry = try ensureRegistry(isolate);
    if (registry.ended) return error.AgentEnded;
    // The walk runs inside the collector and makes nothing (design 4.4).
    invariant.assert(!registry.in_walk, @src());
    const node = targetOf(instance) orelse return error.NotANode;
    const slot = runtime.lifetime.slotOf(node);
    if (!slot.isEmpty()) return error.AlreadyWrapped;
    // Object::Wrap points an API object at the anchor: one made from a
    // template, as the binding's are. Asked before the count is taken.
    if (!ffi.v8_NodeWrapper_Wrappable(isolate, box)) return error.NotAnApiObject;
    // 1. The wrapper's reference, before anything can see the wrapper: a
    //    node's first wrapper adopts its creator's.
    const target = runtime.lifetime.wrapperAcquired(instance) orelse return error.NotANode;
    invariant.assert(target == node, @src());
    // 3-6. The slot's reference is droppable - V8 may reclaim an unmodified
    // wrapper nothing reaches in a young collection - unless the node keeps
    // values for script (a listener, a registered observer: refcount step 8),
    // which the walk comes to by its wrapper alone
    // (engine.keepWrapperInYoungCollections).
    ffi.v8_NodeWrapper_Attach(isolate, box, @ptrCast(slot), !runtime.lifetime.keepsValues(node));
    if (counts_live) registry.live += 1;
    return .{ .handle = @ptrCast(slot), .box = box };
}

/// The end of `adopt`: a kept node's anchor becomes a traced root, then the
/// box's strong hold goes - from here only script, the walk and the keeps
/// hold the wrapper.
pub fn arm(isolate: *ffi.Isolate, instance: *runtime.Instance, adopted: Adopted) void {
    defer ffi.v8_Object_Dispose(adopted.box);
    const slot: *NodeWrapperSlot = @ptrCast(@alignCast(adopted.handle));
    if (slot.isEmpty()) return;
    if (registryOf(isolate)) |registry| if (registry.liveKeep(instance)) |entry| holdKept(isolate, instance, slot, entry);
}

/// A kept node's wrapper (`slot`, not empty) is held: its anchor a traced
/// root, or - in a detached realm, which lives on only while script reaches
/// anything of it - by an edge from the realm's global object
/// (WrapperCache.detach's rule for its entries).
fn holdKept(isolate: *ffi.Isolate, instance: *runtime.Instance, slot: *NodeWrapperSlot, kept: *Keep) void {
    const wrapper_cache = @import("wrapper_cache.zig");
    if (wrapper_cache.detachedHolderOf(instance)) |holder| {
        if (!kept.retained) {
            wrapper_cache.retainKept(holder, @ptrCast(slot));
            kept.retained = true;
        }
        if (kept.root) |root| ffi.v8_NodeWrapper_Unroot(root);
        kept.root = null;
        return;
    }
    if (kept.root == null) kept.root = ffi.v8_NodeWrapper_Root(isolate, @ptrCast(slot));
}

/// engine.keepWrapperInYoungCollections for a node
/// (wrapper_cache.keepWrapperInYoungCollections): `instance` keeps values
/// for script from now on. Each wrapper it has - the main world's, in its
/// slot, and each isolated world's, in that world's wrapper cache
/// (protocol_worlds.keepNodeWrappersInYoungCollections) - has its droppable
/// reference made again as a default one: a root in a young-generation
/// collection, traced by the walk in a full one as before (v8_NodeWrapper_
/// KeepInYoungCollections). A world it is not wrapped in yet needs nothing
/// now: the wrap asks runtime.lifetime.keepsValues when it makes the wrapper
/// (`adopt`; WrapperCache.set for a world's). So a node with no wrapper at
/// all costs two loads and one call into the isolate's record here. A node
/// of an ended agent, or an instance that is no node, is left alone.
pub fn keepInYoungCollections(instance: *runtime.Instance) void {
    const slot = slotOfInstance(instance) orelse return;
    const isolate = isolateOfInstance(instance) orelse return;
    const registry = registryOf(isolate) orelse return;
    if (registry.ended) return;
    if (!slot.isEmpty()) ffi.v8_NodeWrapper_KeepInYoungCollections(isolate, @ptrCast(slot), true);
    if (registry.worlds) |worlds| @import("protocol_worlds.zig").keepNodeWrappersInYoungCollections(worlds, isolate, instance);
}

/// `instance` is about to have something wait for its wrapper - a keep, an
/// edge or a traced value taken before script saw it: a node says so itself,
/// so that no wrap of it takes the short way past what waits
/// (plain_node_wrap.zig). Every source calls it, before it records; for an
/// instance that is no node there is nothing to say.
pub fn noteWrapWaits(instance: *runtime.Instance) void {
    const dom = @import("dom");
    const node = targetOf(instance) orelse return;
    dom.wrapper_tracing.noteWrapWaits(@ptrCast(@alignCast(node)));
}

/// What waits for the wrapper of `instance`, a node, or null: every source
/// `noteWrapWaits` speaks for, asked itself (plain_node_wrap.zig `audit`).
pub fn waitsForWrapper(cache: *@import("wrapper_cache.zig").WrapperCache, registry: *Registry, instance: *runtime.Instance) ?[]const u8 {
    if (registry.liveKeep(instance) != null) return "a pending-activity keep";
    if (cache.hasDeferredEdges(instance)) return "an edge";
    if (cache.unwrapped_traced_owners.get(instance)) |generation| {
        if (generation == runtime.SlabAllocator.generationOf(instance)) return "a traced value";
    }
    return null;
}

/// engine.keepPlatformObjectAliveChecked for a node: one more counted keep.
/// The first holds the wrapper, if the node has one, and a wrap made while a
/// keep remains (`arm`). `error.OutOfMemory` when the agent's keep table (or
/// the registry it lives in) could not take the node: no keep was taken
/// then, and the caller releases none (lane traceerr1 - it was dropped, and
/// the owner's release ended another's keep or none). A node of an agent
/// that ended, or of an isolate with no record, is kept by nothing and
/// needs nothing, as before.
///
/// A node of an agent that waits for its isolate has no wrapper, and is counted there.
pub fn keepChecked(instance: *runtime.Instance) error{OutOfMemory}!void {
    if (waitingOf(instance)) |record| {
        noteWrapWaits(instance);
        _ = try record.waiting.?.node_keeps.add(record.allocator, instance);
        return;
    }
    const isolate = isolateOfInstance(instance) orelse return;
    const registry = ensureRegistry(isolate) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoIsolateRecord => return,
    };
    noteWrapWaits(instance);
    const kept = try registry.keeps.add(registry.allocator, instance);
    if (kept.count != 1) return;
    const slot = slotOfInstance(instance) orelse return;
    if (slot.isEmpty()) return;
    holdKept(isolate, instance, slot, kept);
}

/// engine.releasePlatformObject for a node: one keep ends; at the last its
/// root goes. A release with no keep - never taken, or taken once and
/// released twice - changes nothing and is reported in Debug, as the
/// wrapper cache's `unmatchedRelease` does; one whose node was freed since
/// (its slot reissued) just goes.
pub fn release(instance: *runtime.Instance) void {
    if (waitingOf(instance)) |record| return record.waiting.?.node_keeps.end(instance);
    const isolate = isolateOfInstance(instance) orelse return;
    const registry = registryOf(isolate) orelse return unmatchedRelease(instance);
    registry.keeps.end(instance);
}

/// The record of `instance`'s agent while that waits for its isolate.
fn waitingOf(instance: *runtime.Instance) ?*@import("protocol_agents.zig").AgentRecord {
    const record = @import("waiting_agent.zig").recordNamed(instance.ctx.agent orelse return null) orelse return null;
    return if (record.waiting != null) record else null;
}

/// `instance`'s last keep ended in a detached realm: the retained store's edge
/// to its wrapper (`holdKept`, `detachRealm`) is withdrawn. Nothing when the
/// realm has ended, or its wrapper was severed with the node
/// (`nodeDestroyed`): what the store keeps then reaches nothing.
fn withdrawRetained(instance: *runtime.Instance) void {
    const wrapper_cache = @import("wrapper_cache.zig");
    const holder = wrapper_cache.detachedHolderOf(instance) orelse return;
    const slot = slotOfInstance(instance) orelse return;
    if (slot.isEmpty()) return;
    wrapper_cache.withdrawKept(holder, @ptrCast(slot));
}

fn unmatchedRelease(instance: *runtime.Instance) void {
    if (@import("builtin").mode == .debug) log.err("releasePlatformObject on a {s} with no keep left: an owner released a keep it did not take", .{instance.vtable.name});
}

/// A realm is detached (WrapperCache.detach, `holder` its global object):
/// each kept, wrapped node of it is kept by an edge from that global instead
/// of a root on its anchor, as the cache's own entries are - until its last
/// keep ends (`release`).
pub fn detachRealm(cache_storage: *anyopaque, holder: *ffi.Value) void {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return;
    const registry = registryOf(isolate) orelse return;
    // Collected first, then held: a retain allocates, and nothing below
    // may meet the table changing under its iterator.
    var kept: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    defer kept.deinit(registry.allocator);
    var it = registry.keeps.map.iterator();
    while (it.next()) |kv| {
        const instance = kv.key_ptr.*;
        if (kv.value_ptr.generation != runtime.SlabAllocator.generationOf(instance) or kv.value_ptr.count == 0 or kv.value_ptr.retained) continue;
        if (instance.ctx.getV8WrapperCacheStorage() != cache_storage) continue;
        kept.append(registry.allocator, instance) catch return;
    }
    for (kept.items) |instance| {
        const entry = registry.liveKeep(instance) orelse continue;
        const slot = slotOfInstance(instance) orelse continue;
        if (slot.isEmpty() or entry.retained) continue;
        @import("wrapper_cache.zig").retainKept(holder, @ptrCast(slot));
        entry.retained = true;
        if (entry.root) |root| ffi.v8_NodeWrapper_Unroot(root);
        entry.root = null;
    }
}

/// engine.platformObjectDestroyed for a node: its teardown began (a forced
/// realm end's, or a tree's). A wrapper still in its slot is severed - its
/// anchor lets go of the slot, so nothing in script reaches the node through
/// it from here - and the slot emptied, its keep's root dropped and its
/// reference released, while the node is still there (the wrapper cache's
/// markAsCleanedUp did the same for an entry).
pub fn nodeDestroyed(instance: *runtime.Instance) void {
    const target = targetOf(instance) orelse return;
    const slot = runtime.lifetime.slotOf(target);
    if (slot.isEmpty()) return;
    const isolate = isolateOfInstance(instance);
    const registry = if (isolate) |i| registryOf(i) else null;
    if (registry) |r| if (r.keeps.map.getPtr(instance)) |entry| {
        if (entry.root) |root| ffi.v8_NodeWrapper_Unroot(root);
        entry.root = null;
    };
    if (isolate == null) log.err("a node wrapper ended with no isolate to sever it in", .{});
    // The last element may have been made by this one, a document.
    if (isolate) |i| plain_node_wrap.forgetMade(i);
    if (registry) |r| r.young.apart();
    ffi.v8_NodeWrapper_End(isolate, @ptrCast(slot));
    if (registry) |r| {
        if (counts_live) r.live -= 1;
    } else log.err("a node wrapper ended with no registry", .{});
    if (instanceOfTarget(target)) |node_instance| runtime.instance_lifecycle.markWrapperGone(node_instance);
    runtime.lifetime.wrapperReleased(target);
}

/// A realm's end (context_manager.removeContextByKey, before its
/// coordinated teardown judges its trees): the references of the realm's
/// node wrappers that a collection found dead and whose release still waits
/// for the agent's drain are released now - a walk holding the agent's
/// teardowns (engine.deferTeardowns) does not hold these back: the realm's
/// end is no walk. They only count (`releaseOne`): a tree they leave with no
/// hold is queued by the counts and freed with the realm's other garbage.
/// Refcount step 7b: no node is freed here, whatever its counts.
pub fn releaseRealm(realm: runtime.Context) void {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return;
    const registry = registryOf(isolate) orelse return;
    // Its removals reorder the list: the next callback's look judges afresh,
    // and the next step counts what waits afresh.
    registry.judged_old = 0;
    registry.left_by_step = 0;
    var at: usize = 0;
    while (at < registry.released.items.len) {
        const released = registry.released.items[at];
        if (released.instance.ctx != realm) {
            at += 1;
            continue;
        }
        _ = registry.released.swapRemove(at);
        releaseOne(released);
    }
}

// ============================================================================
// The walk (the wrapper redesign's P5, design 3.3 and 4.4)
// ============================================================================

/// engine.Tracer on V8: the cppgc visitor of the collection's atomic pause
/// that reached a node anchor (or the anchors' registry, for the keeps), and
/// the agent's registry, whose `visited` set dedupes the walk. Made on the
/// stack of `traceAnchor` / `traceKeeps` for one walk; never stored.
pub const Tracer = struct {
    /// The cppgc::Visitor, BORROWED for the Trace call.
    visitor: *anyopaque,
    registry: *Registry,
};

/// engine.traceNodeWrapper: the slot's wrapper is kept - its TracedReference
/// traced through the collection's visitor (v8_NodeTracer_TraceSlot), which
/// marks the TracedNode and the wrapper and, through it, its anchor.
pub fn traceNodeWrapper(tracer: *Tracer, slot: *const NodeWrapperSlot) void {
    // And the node's wrappers in the agent's other worlds (protocol_worlds:
    // a world's wrapper lives while the walk keeps its node's tree, as
    // Blink's DOMDataStore for a non-main world keeps it by an ephemeron),
    // whether or not the main world wrapped the node.
    if (tracer.registry.worlds) |worlds| traceWorldWrappersOfSlot(worlds, tracer, slot);
    if (slot.isEmpty()) return;
    if (wrapper_trace_check) tracer.registry.traced.put(tracer.registry.allocator, @intFromPtr(slot), {}) catch {};
    ffi.v8_NodeTracer_TraceSlot(tracer.visitor, @ptrCast(@constCast(slot)));
}

/// `traceNodeWrapper`'s world half: the node whose slot `slot` is, and its
/// wrapper in each world realm of its relevant realm.
fn traceWorldWrappersOfSlot(worlds: *const @import("protocol_worlds.zig").AgentWorlds, tracer: *Tracer, slot: *const NodeWrapperSlot) void {
    const instance = instanceOfTarget(runtime.lifetime.targetOfSlot(@constCast(slot))) orelse return;
    @import("protocol_worlds.zig").traceWorldWrappers(worlds, instance, tracer.visitor);
}

/// The agent whose isolate this is has isolated worlds (`worlds`, from its
/// record), or - null, its end - no longer: its walks keep world wrappers
/// from now on (`Registry.worlds`). The registry is made if the agent has
/// none yet; without one (no memory) world wrappers are only script's.
pub fn noteWorlds(isolate: *ffi.Isolate, worlds: ?*const @import("protocol_worlds.zig").AgentWorlds) void {
    if (worlds == null) {
        if (registryOf(isolate)) |registry| registry.worlds = null;
        return;
    }
    const registry = ensureRegistry(isolate) catch return;
    registry.worlds = worlds;
}

/// engine.traceVisitOnce: true the first time `key` is offered in this
/// collection. Malloc in the pause (never the V8 or C++ heap); with no
/// memory, true - the tree is walked again, which costs time, never a
/// wrapper.
pub fn traceVisitOnce(tracer: *Tracer, key: *const anyopaque) bool {
    const registry = tracer.registry;
    const at = @intFromPtr(key);
    if (registry.last_visited[0] == at or registry.last_visited[1] == at) return false;
    registry.visit_lookups += 1;
    const entry = registry.visited.getOrPut(registry.allocator, at) catch return true;
    registry.last_visited[1] = registry.last_visited[0];
    registry.last_visited[0] = at;
    return !entry.found_existing;
}

/// NodeAnchor::Trace's step 2 (v8_wrapper.cpp; design 4.4): the anchor of
/// the node slot `raw_slot` was reached in a collection's atomic pause, and
/// its own slot traced; every wrapper its node keeps is traced through
/// `visitor` - the walk (runtime.lifetime.traceTree). The registry is the
/// collecting isolate's: the anchor holds only its slot (16 bytes, design
/// 4.1), so the C++ side finds the record as the current isolate's, which
/// it checks is the one collecting (collectingRecord; the integrator,
/// 2026-11-09 16:45).
fn traceAnchor(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque, visitor: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    const slot: *NodeWrapperSlot = @ptrCast(@alignCast(raw_slot orelse return));
    var tracer: Tracer = .{ .visitor = visitor orelse return, .registry = registry };
    walk(registry, runtime.lifetime.targetOfSlot(slot), &tracer);
    // The anchor's own node's world wrappers: the walk names a lone root's
    // other nodes, never the anchor's own (its slot is traced by the anchor).
    if (registry.worlds) |worlds| traceWorldWrappersOfSlot(worlds, &tracer, slot);
}

/// One walk from `target`, the registry's diagnostics around it.
fn walk(registry: *Registry, target: *anyopaque, tracer: *Tracer) void {
    registry.in_walk = true;
    defer registry.in_walk = false;
    if (runtime.lifetime.traceTree(target, tracer)) registry.walks += 1 else registry.walk_absent = true;
}

/// HolderAnchor::Trace's work (v8_wrapper.cpp; the redesign's P6, design
/// 4.4 "Holders", rule 3.2 (d)): a holder wrapper was reached in a
/// collection's atomic pause; the nodes its instance holds for script are
/// traced through `visitor` - its type's VTable.trace_held_nodes, which
/// asks the walk for each (dom.wrapper_tracing.traceHeld). An instance
/// whose slot was freed or reissued since its anchor was made (the anchor's
/// generation) is not read: the anchor's wrapper outlived it.
fn traceHolder(raw_registry: ?*anyopaque, raw_instance: ?*anyopaque, generation: u64, visitor: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    const instance: *runtime.Instance = @ptrCast(@alignCast(raw_instance orelse return));
    if (runtime.SlabAllocator.generationOf(instance) != generation) return;
    if (runtime.instance_lifecycle.isCleanupStarted(instance)) return;
    // A test that removed the walk removed the holders' walks with it.
    if (!runtime.lifetime.walkInstalled()) return;
    var tracer: Tracer = .{ .visitor = visitor orelse return, .registry = registry };
    // An isolated world's wrapper of a NODE (protocol_worlds.zig; bound to a
    // holder anchor by platform_anchor.bindInWorld): reached, it keeps what a
    // reached NodeAnchor keeps - its node's wrapper in every world (the main
    // world's slot included: `traceNodeWrapper`) and the walk from its node
    // (`walk`: every wrapper its host-including tree and its node document's
    // tree keep). Blink: the world's wrapper reaches the C++ Node, whose
    // Trace reaches its tree and its main-world wrapper.
    if (instance.vtable.counted != null) {
        const target = targetOf(instance) orelse return;
        traceNodeWrapper(&tracer, runtime.lifetime.slotOf(target));
        walk(registry, target, &tracer);
    }
    const trace = instance.vtable.trace_held_nodes orelse return;
    registry.in_walk = true;
    defer registry.in_walk = false;
    trace(instance, &tracer);
    registry.holder_traces += 1;
}

/// A holder's wrapper is about to be bound to its HolderAnchor
/// (platform_anchor.bind, for a type with VTable.trace_held_nodes), so that
/// a collection that keeps the wrapper traces what the holder holds (the
/// redesign's P6): the agent's registry is made first if this is its first
/// wrap - the anchor's Trace reaches the walk's per-collection set through
/// it. Without one (no memory, an isolate with no record) the anchor is
/// bound all the same and traces nothing: its holder's nodes are counted
/// holds, never freed under it.
pub fn prepareHolderTracing(isolate: *ffi.Isolate) void {
    _ = ensureRegistry(isolate) catch {};
}

/// The kept nodes' trees (design 4.4 "Kept nodes", rule 3.2 c), from the
/// anchors' registry's Trace in the atomic pause: every node with a live
/// keep (pending activity) keeps its tree's wrappers, wrapped or not itself
/// - Blink's ActiveScriptWrappableManager traces each active
/// ScriptWrappable. A keep of a realm that is detached or ended keeps
/// nothing (Blink: ScriptWrappableIsActive answers false once its context
/// is destroyed, active_script_wrappable_manager.cc) - its wrapper, if any,
/// is held by an edge from its realm's global object (`holdKept`).
fn traceKeeps(raw_registry: ?*anyopaque, visitor: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    // Marking reached the registry: what its weak processing records from
    // here on died in this collection (`Registry.marking_from`).
    registry.marking_from = registry.released.items.len;
    if (registry.ended) return;
    var tracer: Tracer = .{ .visitor = visitor orelse return, .registry = registry };
    var entries = registry.keeps.map.iterator();
    while (entries.next()) |kv| {
        const instance = kv.key_ptr.*;
        const kept = kv.value_ptr;
        if (kept.count == 0 or kept.retained) continue;
        if (kept.generation != runtime.SlabAllocator.generationOf(instance)) continue;
        if (runtime.instance_lifecycle.isCleanupStarted(instance)) continue;
        if (!instance.ctx.hasEngine()) continue;
        if (@import("wrapper_cache.zig").detachedHolderOf(instance) != null) continue;
        const target = targetOf(instance) orelse continue;
        walk(registry, target, &tracer);
    }
    // The agent's stack roots (refcount step 8): the paths of the event
    // dispatches in flight, whose nodes' listeners are values traced from
    // their wrappers. The queue is read as every binding entry reads it
    // (dom_algorithm.zig: the isolate's own adapter storage, a data slot) -
    // no lock in the pause.
    const storage = @import("isolate_templates.zig").getTemplateStorage(registry.isolate) orelse return;
    const queue = storage.deferred_teardown orelse return;
    if (queue.stack_roots == null) return;
    registry.in_walk = true;
    defer registry.in_walk = false;
    queue.traceStackRoots(&tracer);
}

/// The end of a collection's marking (the anchors' registry's weak
/// processing, every major GC): the walk's sets of this collection go,
/// their capacity kept (a quarter used or less above 4,096 entries gives the
/// rest back).
///
/// [external_memory_at_collection] First, while the walk's set still says
/// which trees this collection kept: the wrappers its marking found dead -
/// recorded since marking reached the registry (`Registry.marking_from`),
/// their references not released yet - are offered to the owner of the
/// counts, and V8 is told the figure less the trees that die with them,
/// before it computes its next limits (external_memory.zig `endOfMarking`).
/// A wrapper an earlier young collection dropped is not offered: this
/// collection's marks say nothing about its tree, and its release decides.
/// The tracer carries the set alone - nothing is marked any more, and the
/// owner calls only traceVisitOnce with it.
fn markedCallback(raw_registry: ?*anyopaque) callconv(.c) void {
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    const recorded = registry.released.items;
    const from = @min(registry.marking_from orelse recorded.len, recorded.len);
    registry.marking_from = null;
    if (!registry.ended) {
        var tracer: Tracer = .{ .visitor = undefined, .registry = registry };
        @import("external_memory.zig").endOfMarking(registry.isolate, recorded[from..], &tracer);
        registry.letStandingGo(from);
    }
    endSet(&registry.visited, registry.allocator);
    registry.last_visited = .{ 0, 0 };
    endSet(&registry.traced, registry.allocator);
    registry.walk_absent = false;
}

fn endSet(set: *std.AutoHashMapUnmanaged(usize, void), alloc: std.mem.Allocator) void {
    if (set.capacity() > 4096 and set.count() * 4 < set.capacity()) {
        set.clearAndFree(alloc);
    } else dropping.all(&set);
}

/// The walk's oracle (-Dv8-wrapper-trace-check; design 7 P5, R2-R3), in every
/// major collection's weak processing before any slot is emptied: `live`
/// are the slots of the anchors the collection kept, `dead` of those it did
/// not. It checks, logging each finding (an error log fails a unit test):
/// 1. every kept anchor's node was reached by the walk itself, not only by
///    its anchor's own slot - a pruning or a dedupe mistake shows here even
///    while the JS edges keep the wrapper (a lone root's walk names nothing:
///    its anchor's own slot is the whole of it);
/// 2. walked UNPRUNED, no tree a kept anchor's node or a live keep keeps
///    holds a wrapper the collection is dropping - what the browsers keep;
/// 3. no dropped anchor's node is in a tree the walk visited.
fn checkWalk(raw_registry: ?*anyopaque, raw_live: ?[*]const ?*anyopaque, live_len: usize, raw_dead: ?[*]const ?*anyopaque, dead_len: usize) callconv(.c) void {
    const live: []const ?*anyopaque = if (raw_live) |l| l[0..live_len] else &.{};
    const dead: []const ?*anyopaque = if (raw_dead) |d| d[0..dead_len] else &.{};
    const registry: *Registry = @ptrCast(@alignCast(raw_registry orelse return));
    // A test's override removed the walk: nothing it should have kept.
    if (registry.walk_absent or runtime.lifetime.installedHooks().trace_tree == null) return;
    const dom = @import("dom");
    const gpa = registry.allocator;
    var dropped: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer dropped.deinit(gpa);
    for (dead) |slot| if (slot) |s| dropped.put(gpa, @intFromPtr(s), {}) catch return;
    var walked: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer walked.deinit(gpa);
    const Check = struct {
        registry: *Registry,
        dropped: *const std.AutoHashMapUnmanaged(usize, void),

        fn wrapped(self: @This(), slot: *NodeWrapperSlot) void {
            if (!self.dropped.contains(@intFromPtr(slot))) return;
            self.registry.trace_check_failures += 1;
            log.err("wrapper-trace-check: a wrapper in a tree a kept wrapper keeps was collected (node type {d})", .{nodeTypeOfSlot(slot)});
        }
    };
    const check: Check = .{ .registry = registry, .dropped = &dropped };
    for (live) |maybe_slot| {
        const slot: *NodeWrapperSlot = @ptrCast(@alignCast(maybe_slot orelse continue));
        const node: *dom.NodeBase = @ptrCast(@alignCast(runtime.lifetime.targetOfSlot(slot)));
        // 1. (A lone root is not walked: its anchor's own slot is all.)
        const lone_self = dom.refcount.root(null, node) == node and dom.wrapper_tracing.isLone(node);
        if (!lone_self and !registry.traced.contains(@intFromPtr(slot))) {
            registry.trace_check_failures += 1;
            log.err("wrapper-trace-check: a kept node wrapper's node was not reached by the walk (node type {d})", .{nodeTypeOfSlot(slot)});
        }
        // 2.
        for (dom.wrapper_tracing.treeRoots(node)) |maybe_root| {
            const tree_root = maybe_root orelse continue;
            const entry = walked.getOrPut(gpa, @intFromPtr(tree_root)) catch return;
            if (entry.found_existing) continue;
            dom.wrapper_tracing.forEachWrapped(tree_root, check, Check.wrapped);
        }
    }
    var entries = registry.keeps.map.iterator();
    while (entries.next()) |kv| {
        const instance = kv.key_ptr.*;
        const kept = kv.value_ptr;
        if (kept.count == 0 or kept.retained or kept.generation != runtime.SlabAllocator.generationOf(instance)) continue;
        if (runtime.instance_lifecycle.isCleanupStarted(instance) or !instance.ctx.hasEngine()) continue;
        if (@import("wrapper_cache.zig").detachedHolderOf(instance) != null) continue;
        const node: *dom.NodeBase = @ptrCast(@alignCast(targetOf(instance) orelse continue));
        for (dom.wrapper_tracing.treeRoots(node)) |maybe_root| {
            const tree_root = maybe_root orelse continue;
            const entry = walked.getOrPut(gpa, @intFromPtr(tree_root)) catch return;
            if (entry.found_existing) continue;
            dom.wrapper_tracing.forEachWrapped(tree_root, check, Check.wrapped);
        }
    }
    // 3.
    for (dead) |maybe_slot| {
        const slot: *NodeWrapperSlot = @ptrCast(@alignCast(maybe_slot orelse continue));
        const node: *dom.NodeBase = @ptrCast(@alignCast(runtime.lifetime.targetOfSlot(slot)));
        const tree_root = dom.refcount.root(null, node);
        if (!registry.visited.contains(@intFromPtr(tree_root))) continue;
        registry.trace_check_failures += 1;
        log.err("wrapper-trace-check: the walk visited a tree whose wrapper the collection dropped (node type {d})", .{node.node_type});
    }
}

fn nodeTypeOfSlot(slot: *NodeWrapperSlot) u16 {
    const node: *@import("dom").NodeBase = @ptrCast(@alignCast(runtime.lifetime.targetOfSlot(slot)));
    return node.node_type;
}

/// The current isolate's walks so far (anchors and keeps), its holder
/// anchors' traces and the oracle's findings (diagnosticCounters'
/// `node_wrapper_walks`, `node_wrapper_holder_traces` and
/// `wrapper_trace_check_failures`).
pub fn walkCountsOfCurrent() struct { walks: u64 = 0, visit_lookups: u64 = 0, holder_traces: u64 = 0, check_failures: u64 = 0 } {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return .{};
    const registry = registryOf(isolate) orelse return .{};
    return .{ .walks = registry.walks, .visit_lookups = registry.visit_lookups, .holder_traces = registry.holder_traces, .check_failures = registry.trace_check_failures };
}

/// How many the current isolate's list of young wrappers has room for (engine.diagnosticCounters).
pub fn youngPlacesOfCurrent() usize {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return 0;
    return (registryOf(isolate) orelse return 0).young.room;
}

/// engine.releaseNodeWrappers: `isolate`'s agent will run no more script.
/// Every node wrapper ends (`Registry.releaseAll`), the keep table goes, and
/// no node is wrapped from here on. Idempotent.
pub fn releaseNodeWrappers(isolate: *ffi.Isolate) void {
    const registry = registryOf(isolate) orelse return;
    registry.ended = true;
    plain_node_wrap.Table.closeAllOf(registry);
    registry.releaseAll();
    registry.keeps.deinit(registry.allocator);
    // Its agent's record goes after this; the holds with it.
    registry.holds = null;
}

/// Live node wrappers of the current isolate's agent (diagnostics:
/// `node_wrappers`).
pub fn liveCount() usize {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return 0;
    if (!counts_live) {
        var stats: ffi.NodeAnchorStats = .{};
        ffi.v8_Debug_NodeAnchorStats(isolate, &stats);
        return @intCast(stats.registered);
    }
    const registry = registryOf(isolate) orelse return 0;
    return registry.live;
}
