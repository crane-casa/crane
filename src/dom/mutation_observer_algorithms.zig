//! Mutation Observer Algorithms (WHATWG DOM Standard §4.3)
//!
//! Spec: https://dom.spec.whatwg.org/#mutation-observers
//!
//! This module implements the mutation observation algorithms:
//! - Queue a mutation record
//! - Queue a tree mutation record
//! - Queue a mutation observer microtask
//! - Notify mutation observers
//!
//! These algorithms are called by DOM mutation operations to notify observers
//! of changes to the tree.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const infra = @import("infra");
const sorting = @import("sorting");
const Allocator = std.mem.Allocator;

// Import DOM types from interfaces (via root.zig re-exports)
const interfaces = @import("interfaces");
const MutationRecord = interfaces.MutationRecord;

// Import dictionary from dictionaries module
const dictionaries = @import("dictionaries");
const MutationObserverInit = dictionaries.MutationObserverInit;
const engine = @import("engine");
const observer_registrations = @import("observer_registrations.zig");
const handles = @import("handles.zig");
const slot_helpers = @import("slot_helpers.zig");
const AgentHost = @import("html_core").agent_host.AgentHost;

const log = std.log.scoped(.mutation_observer);

/// DOM 4.3: "Each similar-origin window agent has a mutation observer
/// microtask queued (a boolean) ... pending mutation observers (a set of zero
/// or more MutationObserver objects) ... signal slots (a set of slots)". The
/// agent's: each agent's host keeps one (html AgentHost.mutation_observers),
/// found from a realm of it (`agentOf`). It was one per THREAD: with two
/// agents on a thread, one agent's queued microtask kept the other from
/// queueing its own, the other's notify ran this agent's observers, and one
/// Browser's page end dropped every agent's pending observers
/// (tests/html/gs3_agent_state_one_thread_test.zig).
pub const MutationObserverAgent = struct {
    /// Whether a mutation observer microtask has been queued
    microtask_queued: bool = false,

    /// Set of mutation observers with pending records
    /// Stores *runtime.Instance pointers to MutationObserver instances.
    /// Each membership holds ONE keep of its observer
    /// (engine.keepPlatformObjectAlive) until "notify mutation observers" has
    /// delivered to it, or its teardown takes it off (`forgetObserver`):
    /// records waiting for delivery are pending activity, as Blink's
    /// MutationObserver::HasPendingActivity answers `!records_.empty()`
    /// (core/dom/mutation_observer.h). A bounded root (refcount design 3,
    /// rule R-a): it ends with the next microtask checkpoint. Since refcount
    /// step 8 it is the only keep an observer takes of itself - the nodes it
    /// observes keep it otherwise, by edges (MutationObserver's
    /// `traceListed`) - so an observer whose nodes and callback script let go
    /// after a mutation still delivers that mutation's records.
    pending_observers: infra.List(*runtime.Instance),

    /// DOM 4.3: the agent's "mutation observer counter (a number), which is
    /// initially 0" - the next MutationObserver's creation index
    /// (`takeCreationIndex`), by which "notify mutation observers" step 2
    /// orders the pending observers.
    observer_counter: u64 = 0,

    /// DOM 4.2.2.5: the agent's signal slots, an ordered set of slots, each of
    /// which says that it is there (slot_helpers.SlotState.signaled; Blink's
    /// HTMLSlotElement::slotchange_event_enqueued_): a page that builds a
    /// thousand components signals thousands before its first microtask
    /// checkpoint.
    signal_slots: std.ArrayListUnmanaged(SignalSlot) = .empty,
    /// Keeps them for script until their slotchange is fired (`SignaledSlots`).
    signaled: SignaledSlots = .{},

    /// "Notify mutation observers" runs for this state (`notifyMutationObservers`):
    /// its callbacks hold it. Not idle meanwhile (`isIdle`).
    notifying: u32 = 0,

    /// Debug builds: how many times the observers that hear of a mutation were
    /// listed (`Records.prepare`).
    lists_made: if (builtin.mode == .debug) u64 else void = if (builtin.mode == .debug) 0 else {},

    allocator: Allocator,

    pub fn init(allocator: Allocator) MutationObserverAgent {
        return .{
            .microtask_queued = false,
            .pending_observers = infra.List(*runtime.Instance).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *MutationObserverAgent) void {
        self.pending_observers.deinit();
        for (self.signal_slots.items) |*entry| entry.leave();
        self.signaled.end();
        self.signal_slots.deinit(self.allocator);
    }

    /// The agent's host ends, after the agent and its DOM: the storage goes,
    /// and whatever is still listed - which its page's end (`resetAgent`) and
    /// each object's teardown (`forgetObserver`, `forgetSlot`) left - is
    /// not touched: its nodes are gone with the agent's DOM.
    pub fn deinitAfterAgent(self: *MutationObserverAgent) void {
        self.pending_observers.deinit();
        self.signal_slots.deinit(self.allocator);
    }

    /// Whether the state holds nothing and nothing holds it: no notify
    /// microtask queued (it borrows the state), none running, no pending
    /// observer, no signal slot. Such a state can be freed and made again
    /// with nothing lost - a window agent's (html AgentHost.WindowAgent)
    /// whose last Window ended. The creation index counter is not in it: it
    /// is the engine agent's (`takeCreationIndex`).
    pub fn isIdle(self: *const MutationObserverAgent) bool {
        return !self.microtask_queued and self.notifying == 0 and self.pending_observers.len == 0 and self.signal_slots.items.len == 0;
    }

    /// "Append observer to the surrounding agent's pending mutation
    /// observers", a set. A membership holds one keep of its observer
    /// (`pending_observers`), which "notify mutation observers" releases once
    /// it is notified - taken before the membership (lane traceerr1).
    fn addPending(self: *MutationObserverAgent, observer: *runtime.Instance) error{OutOfMemory}!void {
        for (self.pending_observers.items()) |pending| if (pending == observer) return;
        engine.keepPlatformObjectAliveChecked(observer) catch return error.OutOfMemory;
        self.pending_observers.append(observer) catch {
            engine.releasePlatformObject(observer);
            return error.OutOfMemory;
        };
    }

    /// Slots left the signal slots: what is left of them is what the
    /// collector is told of.
    fn stillSignaled(self: *MutationObserverAgent) void {
        self.signaled.slots = self.signal_slots.items;
        if (self.signal_slots.items.len == 0) self.signaled.end();
    }
};

/// A slot in the agent's signal slots, with its slab generation when it
/// entered, and the counted reference the set holds it by until its
/// slotchange is fired (refcount step 7's missed holder, lane refcount8: the
/// zombie audit's full sweep found the slotchange taking on a slot whose tree
/// the counts had called garbage). WebKit keeps the signal slot list as
/// GCReachableRefs: a counted reference and the wrapper. A
/// chainless node_holds.CountedRef: the list's items move.
pub const SignalSlot = struct {
    slot: *runtime.Instance,
    generation: u64,
    ref: @import("node_holds.zig").CountedRef = .{},

    /// Whether the slot is still the one that entered.
    fn isLive(self: *const SignalSlot) bool {
        return runtime.SlabAllocator.generationOf(self.slot) == self.generation;
    }

    /// The slot leaves the set, but keeps its reference: it can be signaled
    /// again from here on.
    fn unmark(self: *const SignalSlot) void {
        if (!self.isLive()) return;
        const node = @import("instance_bridge.zig").getNodeBase(@ptrCast(self.slot)) orelse return;
        if (slot_helpers.ownSlotState(node)) |state| state.signaled = false;
    }

    /// The slot leaves the set for good.
    fn leave(self: *SignalSlot) void {
        self.unmark();
        self.ref.release(self.slot);
    }
};

/// What a collection has to know of a list of signal slots while there is any
/// in it: a stack root (runtime.gc.StackRoot), on the agent's queue from the
/// first slot to the last one's end, that keeps the wrapper of each slot, with
/// its tree's, until its slotchange is fired - the event is pending activity,
/// and what script put on the slot is there when its listener reads it. Blink
/// keeps the list as traced Members (MutationObserverAgentData::
/// active_slot_change_list_). Each slot had a keep of its own in the engine's
/// map before (lane ins653).
pub const SignaledSlots = struct {
    /// Set by `begin`.
    root: runtime.gc.StackRoot = undefined,
    queue: ?*runtime.gc.DeferredTeardown = null,
    slots: []const SignalSlot = &.{},

    /// `slots` is the list now: its first slot came, or it moved. `slot` is one of them. An agent with no queue (an
    /// engine-less test's) has no collector to ask.
    fn follow(self: *SignaledSlots, slots: []const SignalSlot, slot: *runtime.Instance) void {
        self.slots = slots;
        if (self.queue != null) return;
        const queue = @import("refcount_teardown.zig").queueOf(slot) orelse return;
        self.root = .{ .trace = trace };
        queue.pushStackRoot(&self.root);
        self.queue = queue;
    }

    fn end(self: *SignaledSlots) void {
        self.slots = &.{};
        const queue = self.queue orelse return;
        queue.removeStackRoot(&self.root);
        self.queue = null;
    }

    /// In a collection's atomic pause: read-only, no allocation, no lock.
    fn trace(root: *runtime.gc.StackRoot, tracer: *engine.Tracer) void {
        const self: *const SignaledSlots = @fieldParentPtr("root", root);
        for (self.slots) |*entry| if (entry.isLive()) if (entry.ref.base) |node| @import("wrapper_tracing.zig").traceHeld(node, tracer);
    }
};

/// The mutation observer state of the agent `realm` belongs to - the
/// surrounding agent, for an object of the realm - kept on its host (html
/// AgentHost.mutation_observers). Null for a realm with no agent, or an agent
/// with no host (an engine-less DOM test's, a bare test agent's): records
/// still reach their observers' record queues there (takeRecords), and no
/// notify is queued.
///
/// [window_agent_microtask_queues] The SIMILAR-ORIGIN WINDOW agent's (lane
/// mtq1, GH #162): the engine runs every Window realm of a Browser in one
/// agent and gives each window agent a microtask queue of its own, so each
/// window agent has its own state too (html AgentHost.mutationObserversOf,
/// by `windowAgentKeyOf`) - one window agent's notify microtask, queued in
/// its queue and discarded with an aborted checkpoint, never keeps another's
/// observers waiting (Blink: MutationObserverAgentData, a Supplement<Agent>).
pub fn agentOf(realm: runtime.Context) ?*MutationObserverAgent {
    const host: *AgentHost = @import("agent_hosts.zig").ofOwnAgent(realm) orelse return null;
    const window_agent = host.windowAgentOfRealm(realm.window_agent_state, windowAgentKeyOf(realm)) orelse return &host.mutation_observers;
    return &window_agent.mutation_observers;
}

/// The key of the similar-origin window agent `realm` is in
/// (runtime.ContextData.agent_cluster): a Window realm's and a world
/// realm's own, a ShadowRealm's its principal realm's; 0 for a realm of no
/// window agent (a worker's).
pub fn windowAgentKeyOf(realm: runtime.Context) u64 {
    if (realm.agent_cluster != 0) return realm.agent_cluster;
    const principal = realm.principal_realm orelse return 0;
    return principal.agent_cluster;
}

/// The engine agent's own state (`AgentHost.mutation_observers`), whatever
/// window agent `realm` is in: where the mutation observer counter is kept -
/// one counter per engine agent orders each window agent's observers as one
/// per window agent would, since creation indexes are only compared inside
/// one agent's pending set.
fn counterOf(realm: runtime.Context) ?*MutationObserverAgent {
    const host: *AgentHost = @import("agent_hosts.zig").ofOwnAgent(realm) orelse return null;
    return &host.mutation_observers;
}

/// Every mutation observer state of `realm`'s engine agent - its own and each
/// window agent's - visited with `visit(context, state)`.
fn forEachState(realm: runtime.Context, context: anytype, comptime visit: fn (@TypeOf(context), *MutationObserverAgent) void) void {
    const host: *AgentHost = @import("agent_hosts.zig").ofOwnAgent(realm) orelse return;
    host.forEachMutationObservers(context, visit);
}

/// `new MutationObserver(callback)` steps 2-3: "Set this's creation index to
/// this's relevant agent's mutation observer counter. Increase this's
/// relevant agent's mutation observer counter by 1." `realm` is the new
/// observer's relevant realm. An agent with no host keeps no state and no
/// notify runs there, so its observers' index is 0.
pub fn takeCreationIndex(realm: runtime.Context) u64 {
    const agent = counterOf(realm) orelse return 0;
    const index = agent.observer_counter;
    agent.observer_counter += 1;
    return index;
}

/// A MutationObserver is going away: take it off the surrounding agent's
/// pending mutation observers, so the notify microtask cannot reach it.
///
/// Every state of the engine agent is looked in, the window agents' too: one
/// that would only take something out makes none, and an observer is listed
/// in the window agent of the node it observes, which is its own's.
pub fn forgetObserver(observer: *runtime.Instance) void {
    forEachState(observer.ctx, observer, forgetObserverIn);
}

fn forgetObserverIn(observer: *runtime.Instance, agent: *MutationObserverAgent) void {
    var i: usize = 0;
    while (i < agent.pending_observers.len) {
        if (agent.pending_observers.get(i) == observer) {
            _ = agent.pending_observers.remove(i) catch break;
            // The membership's keep goes with it.
            engine.releasePlatformObject(observer);
            continue;
        }
        i += 1;
    }
}

/// DOM "signal a slot change", for `slot` (an HTMLSlotElement).
///
/// Spec: https://dom.spec.whatwg.org/#signal-a-slot-change
pub fn signalSlotChange(node: *NodeBase, state: *slot_helpers.SlotState) void {
    // Step 1: "Append slot to slot's relevant agent's signal slots." A set:
    // a slot already in it keeps its place. It leaves the set where the
    // microtask of step 2 empties it, so that is queued still: a host that is
    // filled signals its default slot once for each child.
    if (state.signaled) return;
    const slot = node.registeredInstance() orelse return;
    const agent = agentOf(slot.ctx) orelse return;
    agent.signal_slots.ensureUnusedCapacity(agent.allocator, 1) catch return;
    // Until its slotchange is fired, the slot stays alive whatever script
    // holds - the event is pending activity.
    var entry: SignalSlot = .{ .slot = slot, .generation = runtime.SlabAllocator.generationOf(slot) };
    entry.ref.take(slot, node);
    agent.signal_slots.appendAssumeCapacity(entry);
    agent.signaled.follow(agent.signal_slots.items, slot);
    state.signaled = true;
    // Step 2: "Queue a mutation observer microtask."
    queueMutationObserverMicrotask(agent, slot.ctx) catch |err| {
        std.log.scoped(.mutation_observer).warn("slotchange microtask not queued: {}", .{err});
    };
}

/// `slot` is being torn down: take it out of the signal slots, so that
/// notify cannot reach it, and end the pending activity signaling began.
pub fn forgetSlot(slot: *runtime.Instance) void {
    const node = @import("instance_bridge.zig").getNodeBase(@ptrCast(slot)) orelse return;
    const state = slot_helpers.ownSlotState(node) orelse return;
    if (!state.signaled) return;
    forEachState(slot.ctx, slot, forgetSlotIn);
    state.signaled = false;
}

fn forgetSlotIn(slot: *runtime.Instance, agent: *MutationObserverAgent) void {
    for (agent.signal_slots.items, 0..) |entry, i| {
        if (entry.slot != slot) continue;
        var removed = agent.signal_slots.orderedRemove(i);
        removed.ref.release(slot);
        agent.stillSignaled();
        return;
    }
}

/// DOM "notify mutation observers" step 7, for one slot of signalSet: "fire
/// an event named slotchange, with its bubbles attribute set to true, at
/// slot."
fn fireSlotChange(slot: *runtime.Instance) void {
    // Only script listens for slotchange; with no engine behind the realm (a
    // DOM unit test's context) there is no listener, and an event made there
    // would have no owner to free it (Instance.releaseIfUnwrapped).
    if (!slot.ctx.hasEngine()) return;
    // Nor is one made where nobody on its path listens to anything: script
    // could not tell that it was.
    if (@import("instance_bridge.zig").getNodeBase(@ptrCast(slot))) |node| if (!mayBeHeard(node)) return;
    const webidl = @import("webidl");
    const event = interfaces.Event.call_constructor(
        slot.ctx,
        runtime.DOMString.initInterned("slotchange"),
        webidl.Opt(dictionaries.EventInit).passed(.{ .bubbles = true, .cancelable = false, .composed = false }),
    ) catch return;
    // Not `defer deinit`: a listener can keep the event, and its wrapper
    // then owns it.
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    _ = @import("fire_event.zig").dispatchTrusted(slot, event) catch {};
}

/// Whether an event that bubbles from `slot` and is not composed can pass an
/// object with an event listener, of any type: its path is the tree it is in,
/// up to its shadow root, or to a Document and on to its Window. A node that is
/// itself assigned has a slot of another tree for its parent there: then the
/// dispatch finds out.
fn mayBeHeard(slot: *NodeBase) bool {
    var node = slot;
    while (true) {
        if (node.eventListeners().view().len != 0) return true;
        const parent = node.parent_node orelse return node.node_type == NodeBase.DOCUMENT_NODE;
        if (parent.is_shadow_host) return true;
        node = parent;
    }
}

/// The page of `realm` ends (browser Context.deinit: a host-opened tab's end,
/// or a host page a fresh traversable replaces): the pending mutation
/// observers and signal slots of ITS tab go from its agent's sets, while
/// their nodes are still alive. Every tab of a Browser shares the agent
/// (DOM 4.3: the similar-origin window agent's), so another tab's stay, and
/// are notified by the agent's microtask as before: it is an agent
/// microtask, which no realm's end drops (`mutationMicrotask`), so the
/// queued flag stays as it is. It reset the whole agent - another tab's
/// observer with a record not yet delivered was never notified (lane tab1).
/// An object is the ending page's when its relevant realm is of the page's
/// tab (runtime.TabScope.ofRealm: the page's Windows and frames), or is the
/// page's realm itself when that has no tab.
///
/// Every state of the engine agent, the window agents' too: a page's frames
/// may be in other window agents than its own (a cross-site frame).
pub fn resetPage(realm: runtime.Context) void {
    const page = PageOf{ .realm = realm, .tab = runtime.TabScope.ofRealm(realm) };
    forEachState(realm, page, resetPageIn);
}

fn resetPageIn(page: PageOf, agent: *MutationObserverAgent) void {
    var i: usize = 0;
    while (i < agent.pending_observers.len) {
        const observer = agent.pending_observers.get(i) orelse break;
        if (page.holds(observer)) {
            _ = agent.pending_observers.remove(i) catch break;
            // The membership's keep goes with it (refcount step 8: every
            // observer listed is alive - a teardown takes its observer off,
            // `forgetObserver` - and holds one keep per membership). Out of
            // the list first, so a teardown the release runs finds nothing.
            engine.releasePlatformObject(observer);
            continue;
        }
        i += 1;
    }
    var at: usize = 0;
    while (at < agent.signal_slots.items.len) {
        // A slot freed meanwhile is the page's to drop too: its realm ended.
        if (agent.signal_slots.items[at].isLive() and !page.holds(agent.signal_slots.items[at].slot)) {
            at += 1;
            continue;
        }
        var entry = agent.signal_slots.orderedRemove(at);
        entry.leave();
    }
    agent.stillSignaled();
}

/// The objects of one page (`resetPage`).
const PageOf = struct {
    realm: runtime.Context,
    tab: ?*runtime.TabScope,

    fn holds(self: PageOf, object: *runtime.Instance) bool {
        if (object.ctx == self.realm) return true;
        const tab = self.tab orelse return false;
        return runtime.TabScope.ofRealm(object.ctx) == tab;
    }
};

/// One mutation, as "queue a mutation record of type for target with name,
/// namespace, oldValue, addedNodes, removedNodes, previousSibling, and
/// nextSibling" is given it. BORROWED for the call: a record takes counted
/// references on what it keeps.
///
/// The nodes come as the tree's own, and no NodeList is made for them here:
/// each record holds them and makes its addedNodes and removedNodes when
/// script first reads one (impls/MutationRecord.zig). The spec's two lists are
/// the same objects in every observer's record; a record's lists are its own
/// here, made from the same nodes in the same order (Blink shares the whole
/// record instead).
pub const Mutation = struct {
    type: MutationType,
    /// An attribute's name - local name and namespace: null for the other
    /// types.
    name: ?attribute_names.NameId = null,
    old_value: OldValue = .none,
    added_nodes: []const *NodeBase = &.{},
    removed_nodes: []const *NodeBase = &.{},
    previous_sibling: ?*NodeBase = null,
    next_sibling: ?*NodeBase = null,

    pub const OldValue = union(enum) {
        none,
        /// An attribute's.
        value: attribute_values.ValueId,
        /// A CharacterData's data, copied into each record that keeps it.
        data: []const u8,
    };
};

/// What step 4.1 gives a new record: `mutation`, of `target`, and whether the
/// observer it is for asked for the old value (mappedOldValue).
pub const NewRecord = struct {
    mutation: *const Mutation,
    target: *NodeBase,
    with_old_value: bool,
};

const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const rare_data = @import("node_rare_data.zig");
const RegisteredObserverOptions = @import("registered_observer.zig").RegisteredObserver.Options;
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");

/// The three record types "queue a mutation record" takes.
pub const MutationType = enum {
    attributes,
    character_data,
    child_list,

    /// The string MutationRecord.type reports.
    pub fn name(self: MutationType) []const u8 {
        return switch (self) {
            .attributes => "attributes",
            .character_data => "characterData",
            .child_list => "childList",
        };
    }
};

/// "Queue a mutation record" step 3.1: whether `options`, registered on a
/// node that is (or is not) the target, wants a record of this type. The
/// spec lists the conditions under which the observer is skipped; this is
/// their negation.
fn wantsRecord(
    options: RegisteredObserverOptions,
    node_is_target: bool,
    mutation_type: MutationType,
    name: ?[]const u8,
    namespace: ?[]const u8,
) bool {
    // "node is not target and options["subtree"] is false"
    if (!node_is_target and !options.subtree) return false;
    switch (mutation_type) {
        .attributes => {
            // "type is "attributes" and options["attributes"] either does not
            // exist or is false"
            if (!options.attributes) return false;
            // "type is "attributes", options["attributeFilter"] exists, and
            // options["attributeFilter"] does not contain name or namespace
            // is non-null"
            if (options.attribute_filter) |filter| {
                if (namespace != null) return false;
                const attr_name = name orelse return false;
                for (filter) |filtered| {
                    if (std.mem.eql(u8, filtered, attr_name)) break;
                } else return false;
            }
            return true;
        },
        // "type is "characterData" and options["characterData"] either does
        // not exist or is false"
        .character_data => return options.character_data,
        // "type is "childList" and options["childList"] is false"
        .child_list => return options.child_list,
    }
}

/// Would "queue a mutation record" of this type for `target` find any
/// interested observer? The same walk as its steps 2 and 3, asked before a
/// record or its node lists exist - the question Blink's
/// MutationObserverInterestGroup answers first - so that a mutation nobody
/// observes costs one walk up the ancestors and allocates nothing.
pub fn hasInterestedObservers(target: *NodeBase, mutation_type: MutationType, name: ?[]const u8, namespace: ?[]const u8) bool {
    // No observer was ever registered on a node of the target's document: none can be on its
    // inclusive ancestors, which share it (lane ins653 D6).
    return observersPossible(target) and isObserved(target, mutation_type, name, namespace);
}

/// `hasInterestedObservers`, where the caller has read that some node of the target's document was observed
/// (NodeBase.DocumentBits.mutation_observers_seen).
pub fn isObserved(target: *NodeBase, mutation_type: MutationType, name: ?[]const u8, namespace: ?[]const u8) bool {
    return firstObserved(target, mutation_type, name, namespace) != null;
}

/// `isObserved`, and where: the nearest of `target`'s inclusive ancestors with a registered observer that wants the record,
/// from which the steps that make it go on (`Records.prepare`). Null, for nobody, is the answer of most changes in a page
/// that has an observer somewhere, and costs nothing more.
pub fn firstObserved(target: *NodeBase, mutation_type: MutationType, name: ?[]const u8, namespace: ?[]const u8) ?*NodeBase {
    var current: ?*NodeBase = target;
    var visited: usize = 0;
    while (current) |node| : (current = node.parent_node) {
        if (rare_data.has(node.rare, .registered_observers)) {
            var entries = node.registeredObservers();
            while (entries.next()) |registered| {
                if (wantsRecord(registered.options, node == target, mutation_type, name, namespace)) return node;
            }
        }
        // A deep target: before climbing further, ask whether any
        // MutationObserver was ever made in its agent. If none was, no node
        // has a registered observer and the rest of the ancestry has nothing
        // to find - where the walk visited every ancestor on every mutation
        // of a deep tree (lane crash1 batch 3: O(nodes x depth) to build
        // one). The agent's mutation observer counter (DOM 4.3) only grows,
        // like Blink's and WebKit's per-document observer-type flags, which
        // their MutationObserverInterestGroup::CreateIfNeeded /
        // createIfNeeded ask before walking (Document::
        // HasMutationObserversOfType / hasMutationObserversOfType). Asked
        // only past `walk_before_asking` ancestors: finding the agent takes
        // the engine's agent-registry lock (engine.hostStateOf), which costs
        // what a walk of about 33 ancestors does (measured below).
        visited += 1;
        if (visited == walk_before_asking and !anyObserverMade(target)) return null;
    }
    return null;
}

/// Whether an observer hears of a child that comes to `parent`, or `goes` from it, some node of whose document was observed
/// (NodeBase.DocumentBits.mutation_observers_seen): it wants the record ("queue a tree mutation record"), or it observes the
/// subtree that the child leaves and follows the child ("remove" step 15, the transient registered observers).
pub fn observesChildren(parent: *NodeBase, goes: bool) bool {
    var current: ?*NodeBase = parent;
    while (current) |node| : (current = node.parent_node) {
        if (!rare_data.has(node.rare, .registered_observers)) continue;
        var entries = node.registeredObservers();
        while (entries.next()) |registered| {
            if (goes and registered.options.subtree) return true;
            if (wantsRecord(registered.options, node == parent, .child_list, null, null)) return true;
        }
    }
    return false;
}

/// Whether a registered observer - transient or not - can be on `node` or its inclusive ancestors:
/// false only when its node document says no MutationObserver was ever registered on one of its
/// nodes (NodeBase.DocumentBits.mutation_observers_seen, set by every registration in
/// NodeBase.appendRegisteredObserver and carried by adoption; lane ins653 D6, [rulings ins653-8,
/// -9]). A node and its ancestors share one node document. Blink's and WebKit's
/// Document::hasMutationObserversOfType and Gecko's MayHaveDOMMutationObservers answer the same
/// question first. True when the node names no live document, so that the walk goes on.
pub inline fn observersPossible(node: *const NodeBase) bool {
    const document = (if (node.node_type == NodeBase.DOCUMENT_NODE) @constCast(node) else node.documentBase()) orelse return true;
    return document.documentBits().mutation_observers_seen;
}

/// How many ancestors a walk for registered observers visits before it asks
/// the agent whether any observer exists (`anyObserverMade`). Measured (lane
/// crash1 batch 3, server1 x86-64, ReleaseSafe, a Browser's page, medians of
/// 5 x 2,000,000 calls): `anyObserverMade` - the agent registry's lock (then engine.agentHost, now engine.hostStateOf)
/// and lookup - 127 ns; walking 64 ancestors' registered observer lists 245
/// ns, 3.8 ns an ancestor. So the lookup is worth about 33 ancestors: a tree
/// up to 32 deep pays only its walk, a deeper one 32 ancestors and one
/// lookup, where it paid its whole depth.
pub const walk_before_asking = 32;

/// Whether a MutationObserver was ever made in the agent `node`'s realm
/// belongs to - true when that cannot be told (no instance, no agent: an
/// engine-less realm keeps no agent state), so that the walk goes on. False
/// means no node of the agent has a registered observer, transient or not.
pub fn anyObserverMade(node: *NodeBase) bool {
    const instance = node.registeredInstance() orelse return true;
    const agent = counterOf(instance.ctx) orelse return true;
    return agent.observer_counter != 0;
}

/// DOM "handle attribute changes" step 1: "Queue a mutation record of
/// "attributes" for element with attribute's local name, attribute's
/// namespace, oldValue, « », « », null, and null."
///
/// `element` is the element's tree node. The attribute's name comes as its id
/// and as the record it names; its old value as its id, or null. The caller
/// keeps both for the call; each record counts references of its own.
pub fn queueAttributeMutationRecord(
    element: *NodeBase,
    id: attribute_names.NameId,
    name: *const attribute_names.QualifiedName,
    old_value: ?attribute_values.ValueId,
) !void {
    try queueRecord(element, &attributeMutation(id, old_value), name);
}

/// The mutation that a change of the attribute `id` is, whose value was
/// `old_value`; null for one that was not there.
pub fn attributeMutation(id: attribute_names.NameId, old_value: ?attribute_values.ValueId) Mutation {
    return .{ .type = .attributes, .name = id, .old_value = if (old_value) |value| .{ .value = value } else .none };
}

/// DOM "replace data" step 4: "Queue a mutation record of "characterData" for
/// node with null, null, node's data, « », « », null, and null."
///
/// `old_data` is copied into each record that keeps it; it may change once
/// this returns.
pub fn queueCharacterDataMutationRecord(node: *NodeBase, old_data: []const u8) !void {
    try queueRecord(node, &.{ .type = .character_data, .old_value = .{ .data = old_data } }, null);
}

/// DOM "queue a tree mutation record" for `target`: "Queue a mutation record
/// of "childList" for target with null, null, null, addedNodes, removedNodes,
/// previousSibling, and nextSibling."
///
/// Spec: https://dom.spec.whatwg.org/#queue-a-tree-mutation-record
pub fn queueTreeMutationRecord(
    target: *NodeBase,
    added_nodes: []const *NodeBase,
    removed_nodes: []const *NodeBase,
    previous_sibling: ?*NodeBase,
    next_sibling: ?*NodeBase,
) !void {
    // Step 1: Assert: either addedNodes or removedNodes is not empty
    invariant.assert(added_nodes.len > 0 or removed_nodes.len > 0, @src());
    try queueRecord(target, &.{
        .type = .child_list,
        .added_nodes = added_nodes,
        .removed_nodes = removed_nodes,
        .previous_sibling = previous_sibling,
        .next_sibling = next_sibling,
    }, null);
}

/// "Queue a mutation record" steps 1 to 3: the observers one mutation
/// interests, each once, in the order the walk met them - the order they join
/// the agent's pending mutation observers (step 4.3) - and whether each asked
/// for the old value (mappedOldValue is oldValue, or null).
///
/// It lives for one call, so it is on the stack while it fits - a few
/// observers, the common case - and on the call's allocator past that: a
/// per-record allocation and free cost a bucket's mmap and munmap under the
/// WPT runner's DebugAllocator once nothing longer-lived shares their size
/// class (lane wr1 b6: crane/ed-mo-parse-page.html ran 2.25x slower;
/// docs/lessons/debugging-a-per-call-allocation-in-a-lonely-size-class-maps-
/// a-page.md; tests/v8/wr6_record_queue_alloc_test.zig).
const InterestedObservers = struct {
    count: usize = 0,
    few: [in_place]Entry = undefined,
    /// All of them, once there are more than `in_place`.
    all: std.ArrayListUnmanaged(Entry) = .empty,

    const Entry = struct {
        observer: *runtime.Instance,
        with_old_value: bool,
        /// The observer's record, once it is made and until it is in the
        /// observer's queue (`Records`). OWNED.
        record: ?*runtime.Instance = null,
    };
    const in_place = 4;

    fn entries(self: *InterestedObservers) []Entry {
        return if (self.count <= in_place) self.few[0..self.count] else self.all.items;
    }

    fn deinit(self: *InterestedObservers, allocator: Allocator) void {
        self.all.deinit(allocator);
    }

    /// Steps 2 and 3 for `mutation` of `target`, whose name's record is
    /// `name`, from `first` on, the nearest ancestor with an observer that
    /// wants the record (`firstObserved`).
    fn find(self: *InterestedObservers, allocator: Allocator, target: *NodeBase, first: *NodeBase, mutation: *const Mutation, name: ?*const attribute_names.QualifiedName) error{OutOfMemory}!void {
        const local_name: ?[]const u8 = if (name) |n| n.local_name else null;
        const namespace: ?[]const u8 = if (name) |n| n.namespace_uri else null;
        // Step 2: "Let nodes be the inclusive ancestors of target."
        var current: ?*NodeBase = first;
        while (current) |node| : (current = node.parent_node) {
            // Step 3: "For each node in nodes, and then for each registered
            // of node's registered observer list:"
            var registrations = node.registeredObservers();
            while (registrations.next()) |registered| {
                const options = registered.options;
                // Step 3.1: skip an observer that does not want this record.
                if (!wantsRecord(options, node == target, mutation.type, local_name, namespace)) continue;
                // Step 3.2.1: "Let mo be registered's observer."
                const observer: *runtime.Instance = @ptrCast(@alignCast(handles.mutationObserverToAnyopaque(registered.observer) orelse continue));
                // Steps 3.2.2 and 3.2.3: null, or oldValue "if either type is
                // "attributes" and options["attributeOldValue"] is true, or
                // type is "characterData" and
                // options["characterDataOldValue"] is true".
                try self.add(allocator, observer, switch (mutation.type) {
                    .attributes => options.attribute_old_value,
                    .character_data => options.character_data_old_value,
                    .child_list => false,
                });
            }
        }
    }

    fn add(self: *InterestedObservers, allocator: Allocator, observer: *runtime.Instance, with_old_value: bool) error{OutOfMemory}!void {
        for (self.entries()) |*entry| if (entry.observer == observer) {
            entry.with_old_value = entry.with_old_value or with_old_value;
            return;
        };
        const entry: Entry = .{ .observer = observer, .with_old_value = with_old_value };
        if (self.count < in_place) {
            self.few[self.count] = entry;
        } else {
            if (self.count == in_place) try self.all.appendSlice(allocator, &self.few);
            try self.all.append(allocator, entry);
        }
        self.count += 1;
    }
};

/// DOM §4.3.2 - Queue a mutation record: the one record queue, which every
/// mutation of a tree, an attribute or a text ends in. `name` is the record
/// of `mutation`'s attribute name.
///
/// Nothing is made unless an observer wants the record, and a document none
/// of whose nodes was ever observed is not even walked.
///
/// Spec: https://dom.spec.whatwg.org/#queueing-a-mutation-record
fn queueRecord(target: *NodeBase, mutation: *const Mutation, name: ?*const attribute_names.QualifiedName) !void {
    if (!observersPossible(target)) return;
    const first = firstObserved(target, mutation.type, if (name) |n| n.local_name else null, if (name) |n| n.namespace_uri else null) orelse return;
    var records: Records = .{};
    defer records.deinit();
    try records.prepare(target, first, mutation, name);
    records.queue();
}

/// "Queue a mutation record" in two parts, for a change that must not fail
/// once it has begun (codegen's direct_members.zig): `prepare` finds the
/// observers, makes their records and asks for every byte, and `queue`, after
/// the change, puts the records where the observers look, which cannot fail.
/// Script sees none of it in between, for none runs. `deinit` ends either way
/// it went: records that were not queued go with it.
///
/// BORROWED: what the mutation names is the caller's until `prepare` returns;
/// each record counts references of its own.
pub const Records = struct {
    interested: InterestedObservers = .{},
    /// Of `interested`'s storage; set once there is anything.
    allocator: ?Allocator = null,
    /// The surrounding agent, when the notify is this mutation's to run: a
    /// realm with no engine behind it (the DOM's own unit tests) has no
    /// microtask queue.
    notifies: ?*MutationObserverAgent = null,

    /// Steps 1 to 5 but the two that anybody could see, for `mutation` of
    /// `target`, which is about to be made and which an observer registered
    /// on `first` wants to hear of (`firstObserved`): the caller asked, so
    /// that a change nobody hears of makes no list. On an error nothing was
    /// done.
    pub fn prepare(self: *Records, target: *NodeBase, first: *NodeBase, mutation: *const Mutation, name: ?*const attribute_names.QualifiedName) !void {
        // A node with no platform object (built below the WebIDL layer) has
        // no observer: script cannot have reached it.
        const node = target.registeredInstance() orelse return;
        const realm = node.ctx;
        errdefer self.drop();

        if (comptime builtin.mode == .debug) if (agentOf(realm)) |state| {
            state.lists_made += 1;
        };

        // Steps 1-3.
        self.allocator = realm.allocator;
        try self.interested.find(realm.allocator, target, first, mutation, name);
        if (self.interested.count == 0) return;

        // The surrounding agent: target's relevant realm's agent. An agent
        // with no host keeps no state: the records wait in the observers'
        // queues.
        const agent = agentOf(realm);

        // Step 4: "For each observer → mappedOldValue of
        // interestedObservers:"
        for (self.interested.entries()) |*entry| {
            const waiting = observer_registrations.recordQueueOf(entry.observer) orelse continue;
            // Room first: a record made is a record queued.
            try waiting.records.ensureUnusedCapacity(waiting.allocator, 1);
            // Step 4.1: "Let record be a new MutationRecord object with its
            // type set to type, target set to target, attributeName set to
            // name, attributeNamespace set to namespace, oldValue set to
            // mappedOldValue, addedNodes set to addedNodes, removedNodes set
            // to removedNodes, previousSibling set to previousSibling, and
            // nextSibling set to nextSibling." It holds every node it names
            // from here.
            entry.record = try MutationRecord.initWith(realm.allocator, realm, .{ .record = NewRecord{
                .mutation = mutation,
                .target = target,
                .with_old_value = entry.with_old_value,
            } });
            // Step 4.3: "Append observer to the surrounding agent's pending
            // mutation observers." One with no record is passed by when they
            // are notified.
            if (agent) |state| try state.addPending(entry.observer);
        }

        // Step 5: Queue a mutation observer microtask.
        const state = agent orelse return;
        if (state.microtask_queued) return;
        const queued: engine.Error!void = if (realm.agent != null) engine.queueAgentMicrotask(realm, mutationMicrotask, state) else error.NotSupported;
        queued catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            self.notifies = state;
            return;
        };
        state.microtask_queued = true;
    }

    /// Step 4.2: "Enqueue record to observer's record queue", for each.
    pub fn queue(self: *Records) void {
        for (self.interested.entries()) |*entry| {
            const record = entry.record orelse continue;
            entry.record = null;
            observer_registrations.recordQueueOf(entry.observer).?.records.appendAssumeCapacity(record);
        }
        if (self.notifies) |agent| notifyMutationObservers(agent) catch |err| log.warn("mutation observers not notified: {}", .{err});
    }

    pub fn deinit(self: *Records) void {
        self.drop();
        if (self.allocator) |allocator| self.interested.deinit(allocator);
    }

    /// The change is not made after all: the records go.
    fn drop(self: *Records) void {
        for (self.interested.entries()) |*entry| {
            const record = entry.record orelse continue;
            entry.record = null;
            runtime.Instance.deinit(record);
        }
    }
};

/// DOM "add transient registered observers" steps 7-8, for `observer`, which
/// a transient registered observer was just added for: "Append observer to
/// the surrounding agent's pending mutation observers" - the agent of
/// `realm` - and "queue a mutation observer microtask", so its transient
/// registered observers are removed at the next notify even if no record is
/// queued for it.
///
/// Spec: https://dom.spec.whatwg.org/#add-transient-registered-observers
pub fn transientObserverAdded(observer: *runtime.Instance, realm: runtime.Context) !void {
    const agent = agentOf(realm) orelse return;
    try agent.addPending(observer);
    try queueMutationObserverMicrotask(agent, realm);
}

/// DOM §4.3 - Queue a mutation observer microtask
///
/// Queue a microtask to notify mutation observers.
///
/// Spec: https://dom.spec.whatwg.org/#queue-a-mutation-observer-compound-microtask
///
/// `agent` is the surrounding agent's state, and `realm` a realm of it.
fn queueMutationObserverMicrotask(agent: *MutationObserverAgent, realm: runtime.Context) !void {

    // Step 1: If the surrounding agent's mutation observer microtask queued is true, then return
    if (agent.microtask_queued) return;

    // Step 2: Set the surrounding agent's mutation observer microtask queued to true
    agent.microtask_queued = true;

    // Step 3: Queue a microtask to notify mutation observers
    queueNotifyMicrotask(agent, realm) catch {
        // If queueing fails, fall back to synchronous execution
        log.warn("the notify microtask could not be queued; notifying now", .{});
        try notifyMutationObservers(agent);
    };
}

/// The microtask's steps: notify mutation observers, for the agent whose
/// state its data is (BORROWED: the agent's host outlives every microtask of
/// the agent). It owns no data: the agent's state holds what it needs, so a
/// microtask the agent's queue discards (a terminated checkpoint) leaves
/// nothing behind. It used to carry a context holding the allocator, which
/// leaked whenever the microtask never ran (lane leaks1,
/// tests/v8/microtask_dropped_end_test.zig). It stays an agent microtask, not
/// a realm one (engine.queueRealmMicrotask): it notifies every pending
/// observer of the agent, whichever realm queued it, so the end of that
/// realm must not drop it.
fn mutationMicrotask(data: ?*anyopaque) void {
    const agent: *MutationObserverAgent = @ptrCast(@alignCast(data orelse return));

    // Out of memory before any observer was notified: the observers stay
    // pending, and the next mutation's microtask notifies them.
    notifyMutationObservers(agent) catch |err| {
        log.warn("notify mutation observers failed: {s}", .{@errorName(err)});
    };
}

/// DOM "queue a mutation observer microtask", step 3: queue a microtask to
/// notify mutation observers, in the agent of `realm` - the surrounding
/// agent, which the caller names by a realm of it.
///
/// Spec: https://dom.spec.whatwg.org/#queue-a-mutation-observer-compound-microtask
fn queueNotifyMicrotask(state: *MutationObserverAgent, realm: runtime.Context) !void {
    // [window_agent_microtask_queues] In `realm`'s window agent's queue,
    // whichever realm is current (engine.queueAgentMicrotask): the state is
    // that window agent's, and so is the notify that empties it.
    const queued: engine.Error!void = if (realm.agent != null) engine.queueAgentMicrotask(realm, mutationMicrotask, state) else error.NotSupported;
    queued catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // No engine behind the realm (unit tests of the DOM alone), so
            // no microtask queue: notify now.
            else => try notifyMutationObservers(state),
        }
    };
}

/// One observer of "notify mutation observers" step 2's notifyList.
const Notified = struct {
    observer: *runtime.Instance,
    /// Its slab generation as the list was made: a callback earlier in the
    /// loop can run script, and script can let a later observer go - its
    /// teardown takes it off the pending list, but not off this one.
    generation: u64,
    creation_index: u64,

    fn of(observer: *runtime.Instance) Notified {
        return .{
            .observer = observer,
            .generation = runtime.SlabAllocator.generationOf(observer),
            .creation_index = observer_registrations.creationIndexOf(observer),
        };
    }

    /// Step 2's order. Creation indexes in one agent are unique.
    fn createdBefore(_: void, a: Notified, b: Notified) bool {
        return a.creation_index < b.creation_index;
    }

    fn isAlive(self: *const Notified) bool {
        return runtime.SlabAllocator.generationOf(self.observer) == self.generation;
    }
};

/// DOM §4.3 - Notify mutation observers
///
/// Invoke callbacks for all pending mutation observers.
///
/// Spec: https://dom.spec.whatwg.org/#notify-mutation-observers
pub fn notifyMutationObservers(agent: *MutationObserverAgent) !void {
    const allocator = agent.allocator;
    // Held while its callbacks run: a window agent's state is not freed
    // under its notify (MutationObserverAgent.isIdle).
    agent.notifying += 1;
    defer agent.notifying -= 1;

    // Step 1: Set the surrounding agent's mutation observer microtask queued to false
    agent.microtask_queued = false;

    // Step 2: "Let notifyList be the result of sorting the surrounding
    // agent's pending mutation observers in ascending order, with a being
    // less than b if a's creation index is less than b's creation index."
    // (whatwg/dom#1507, 2026-10-09: the order the observers were created in,
    // as Blink's DeliverMutations - std::sort by ObserverLessThan, priority_
    // - and WebKit's notifyMutationObservers - std::ranges::sort by
    // m_priority - already did; not the order they became pending.) Every
    // observer listed is alive: its teardown takes it off the list
    // (`forgetObserver`).
    // Most pages have one or two: the list is on the stack while it fits.
    const pending = agent.pending_observers.items();
    var few: [4]Notified = undefined;
    const made: ?[]Notified = if (pending.len <= few.len) null else try allocator.alloc(Notified, pending.len);
    defer if (made) |list| allocator.free(list);
    const notify_list = made orelse few[0..pending.len];
    for (pending, notify_list) |observer, *entry| entry.* = .of(observer);
    if (notify_list.len > 1) sorting.stable(Notified, notify_list, {}, Notified.createdBefore);

    // Step 3: Empty the surrounding agent's pending mutation observers
    agent.pending_observers.clear();

    // Step 4: "Let signalSet be a clone of the surrounding agent's signal
    // slots."
    // Step 5: "Empty the surrounding agent's signal slots." The list's memory
    // goes with this call: the agent outlives every page, and nothing else
    // would ever return it.
    var signal_set = agent.signal_slots;
    agent.signal_slots = .empty;
    agent.signaled.end();
    const signal_allocator = agent.allocator;
    defer signal_set.deinit(signal_allocator);
    // Each is kept until its event has been fired, and can be signaled again
    // by the first listener.
    var firing: SignaledSlots = .{};
    defer firing.end();
    if (signal_set.items.len != 0) firing.follow(signal_set.items, signal_set.items[0].slot);
    for (signal_set.items) |*entry| entry.unmark();

    // Step 6: "For each mo of notifyList:"
    for (notify_list) |*entry| {
        const mo_instance = entry.observer;
        // An observer a callback's script let go and its teardown freed took
        // its keep with it (`forgetObserver`); every other one's keep - its
        // pending membership's, which step 3 ended - goes once it has been
        // notified, its callback returned.
        if (!entry.isAlive()) continue;
        defer if (entry.isAlive()) engine.releasePlatformObject(mo_instance);

        // Step 6.1: "Let records be a clone of mo's record queue." Step 6.2:
        // "Empty mo's record queue." Together a move: the queue's list is
        // taken whole, which allocates nothing. (A clone appended `catch
        // continue`: out of memory, a record left the queue without
        // reaching the clone, and was neither delivered nor freed.)
        var taken: observer_registrations.RecordQueue = if (observer_registrations.recordQueueOf(mo_instance)) |queue| queue.take() else .{ .allocator = allocator };
        // Empty once its records are delivered: only the list's memory.
        defer taken.records.deinit(taken.allocator);
        const records = taken.records.items();

        // Step 6.3: "For each node of mo's node list, remove all transient
        // registered observers whose observer is mo from node's registered
        // observer list."
        observer_registrations.removeTransients(mo_instance);

        // Step 6.4: If records is not empty, then invoke mo's callback with « records, mo »
        if (records.len > 0) {
            // The records are TAKEN on every path, failure included
            // (observer_registrations.Implementation.invoke_callback):
            // wrapped, they are the wrapper cache's; not, the observer frees
            // them. So a failure frees nothing here - this catch used to
            // free them all again, a double free whenever wrapping or the
            // call failed (lane leaks6).
            observer_registrations.invokeCallback(mo_instance, records) catch |err| {
                // The host's abort ended the callback (a navigation away,
                // Runtime.terminateExecution, the Browser's stop): no
                // failure (engine.Error.ScriptAborted; GitHub #612).
                if (err == error.ScriptAborted) {
                    log.debug("an observer's callback was aborted", .{});
                } else {
                    log.warn("invoking an observer's callback failed: {s}", .{@errorName(err)});
                }
            };
        }
    }

    // Step 7: "For each slot of signalSet: fire an event named slotchange,
    // with its bubbles attribute set to true, at slot."
    for (signal_set.items, 1..) |*entry, fired| {
        // A slot its realm's end freed meanwhile (generation), is skipped.
        if (entry.isLive()) fireSlotChange(entry.slot);
        // Its pending activity ends with its event, and the reference with it
        // (or is forgotten, for a slot freed meanwhile). A listener that
        // signaled the slot again put it back in the (emptied) set with a
        // reference of its own.
        firing.slots = signal_set.items[fired..];
        entry.ref.release(entry.slot);
    }
}

// Tests
