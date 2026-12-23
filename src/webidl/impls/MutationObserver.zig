//! Implementation for MutationObserver interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-mutationobserver
//! WHATWG DOM Standard §7.1
//!
//! MutationObservers can be used to observe mutations to the tree of nodes.
//! They maintain a list of observed nodes and a queue of pending mutation records.
//!
//! Migrated from: webidl/src/dom/MutationObserver.zig

const std = @import("std");
const log = std.log.scoped(.mutation_observer);
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const invariant = @import("invariant");
const infra = @import("infra");
const MutationObserver = interfaces.MutationObserver;

// DOM imports for registered observer integration
const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;
const RegisteredObserver = dom_module.node_base.RegisteredObserverType;
const RecordQueue = dom_module.observer_registrations.RecordQueue;
const handles = dom_module.handles;
const NodeBase = dom_module.NodeBase;

/// A weak reference to a node (refcount design 1.3 and 1.6, lane refcount5,
/// step 5c): its tree node, its Instance and the Instance's slab generation.
/// It never counts - DOM gives a MutationObserver's node list and transient
/// node set as lists of weak references, and a registry that counted its
/// node would keep it alive through its own registration. The node's own
/// teardown takes it off the lists (`dom.observer_registrations.releaseList`
/// runs before Node.deinit frees the NodeBase), and the generation is what
/// tells a list a teardown sweep that frees nodes and observers in no order
/// already took it.
const WeakNode = dom_module.refcount.WeakRef(NodeBase);

pub const State = MutationObserver.State;

pub const ImplError = error{
    NotImplemented,
    TypeError,
    OutOfMemory,
};

/// Internal state for MutationObserver
/// Spec: https://dom.spec.whatwg.org/#mutationobserver
///
/// What every observer keeps, observing or not, by value in its own State
/// (runtime.OwnState): a constructed observer is its slot and ONE block, as
/// an Event is; this one's is 48 bytes. In a block of its own it cost every
/// observer a second allocation, zeroed on free and verified on reissue, and
/// 32 bytes more that wait for a collection with it (node650, GitHub #650).
/// Blink and WebKit keep these in the MutationObserver object itself
/// (mutation_observer.h delegate_, priority_; MutationObserver.h m_callback,
/// m_priority). What it uses only while it is registered on a node or holds
/// records is a block of its own (`Observing`).
pub const InternalState = struct {
    /// runtime.FlattenedState's `_embedded`: the observer's State holds it.
    pub const embedded_in_state = true;

    /// The observer's callback, a MutationCallback value: OWNED, released in
    /// deinit - a TRACED hold (engine.TracedHold; refcount step 8, decision
    /// D7): the observer's holder anchor keeps it when a collection reaches
    /// the observer's wrapper (`traceHeldNodes`), and nothing roots it, so a
    /// callback that closes over its observer, or over the nodes it
    /// observes, no longer keeps them alive. Blink traces its delegate_
    /// (MutationObserver::Trace); WebKit marks the callback from the
    /// observer's wrapper (JSMutationObserver::
    /// visitAdditionalChildrenInGCThread). Strong on an engine with no
    /// traced values. An empty hold (`no_callback`) before the constructor's
    /// step 1 and after deinit.
    callback: engine.TracedCallback = no_callback,

    /// The node list, the transient node set, the record queue and the
    /// filters: made by the first observe(), freed when all of them are empty
    /// (`endObservingIfIdle`), null meanwhile.
    observing: ?*Observing = null,

    creation: Creation = .{},

    /// Records taken out of the queue that are being wrapped for script
    /// (takeRecords(), notify step 6.4) - unwrapped until the sequence holds
    /// them, so traced from here meanwhile, as the queue is (`traceHeldNodes`).
    /// BORROWED from the step's own frame, which clears it before the list
    /// goes (as an event's path is, dom.event_dispatch EventState.path); null
    /// outside that step. Here and not in `Observing`: script runs while it
    /// is set, and script can free that block.
    delivering: ?*const []const *runtime.Instance = null,

    /// Two facts in one word: an idle observer's State is one 48-byte block.
    const Creation = packed struct(u64) {
        /// DOM 4.3: "a creation index (a number) set on creation" - its
        /// relevant agent's mutation observer counter when it was constructed.
        index: u63 = 0,
        /// Whether its record queue was ever asked for (`recordQueueOf`): only
        /// such an observer can be among its agent's pending mutation
        /// observers. Never cleared.
        was_queued: bool = false,
    };

    const no_callback: engine.TracedCallback = .{ .hold = .{}, .context = null };

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): the records waiting in this observer's queue, or being
    /// wrapped for delivery, are unwrapped - reached only through the
    /// observer - so the nodes they hold are traced from here, each record
    /// through its own VTable (no impl reaches another). Blink's
    /// MutationObserver::Trace visits records_ (core/dom/
    /// mutation_observer.cc, Chromium 131.0.6778.0). In the collector's
    /// atomic pause; reads only. A record already wrapped is traced from its
    /// own wrapper too - the walk's dedupe makes that cheap.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Registry.get(instance) orelse return;
        // The callback (refcount step 8).
        engine.traceHeld(tracer, self.callback.hold);
        if (self.observing) |observing| {
            for (observing.record_queue.records.constItems()) |record| traceRecord(record, tracer);
        }
        if (self.delivering) |records| {
            for (records.*) |record| traceRecord(record, tracer);
        }
    }

    fn traceRecord(record: *runtime.Instance, tracer: *engine.Tracer) void {
        const trace = record.vtable.trace_held_nodes orelse return;
        trace(record, tracer);
    }

    /// runtime.VTable.ends_plainly: it holds no record, no list of its
    /// agent's can name it, and no node lists it or one does by the
    /// registration in its own block (`Observing.isOneRegistration`). So
    /// `deinit` would find the hold of its callback, that block, and nothing
    /// else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "callback", "observing", "creation", "delivering" });
        }
        const self: *const InternalState = &state._embedded;
        if (self.delivering != null or self.creation.was_queued) return false;
        return if (self.observing) |observing| observing.isOneRegistration() else true;
    }

    pub fn letGo(state: anytype) void {
        const self: *InternalState = &state._embedded;
        if (self.observing) |observing| {
            const observer: *runtime.Instance = @ptrCast(@alignCast(handles.mutationObserverToAnyopaque(observing.first.registered.observer).?));
            leaveFirst(observing);
            endObserving(observer, self);
        }
        self.callback.release();
        self.callback = no_callback;
    }

    /// The block was written when the page called observe(), and the heap
    /// writes over all of it as it goes back.
    pub fn askAhead(state: anytype) void {
        const observing: [*]const u8 = @ptrCast(state._embedded.observing orelse return);
        inline for (0..(@sizeOf(Observing) + 63) / 64) |line| @prefetch(observing + line * 64, .{ .rw = .write });
    }
};

/// What an observer keeps while it is registered on a node or holds records:
/// a block made by the first observe() (`ensureObserving`) and freed once
/// everything in it is empty (`endObservingIfIdle`) - disconnect(), the last
/// node going away, the records delivered or taken (node650, GitHub #650).
///
/// Why a block of its own. An observer that observes nothing is, almost
/// always, one its page has finished with: while it observes, its nodes keep
/// it, so script drops it after disconnecting it, and it waits for a
/// collection. With all of this inline it waited with 397 bytes of Crane's
/// heap against a ResizeObserver's 249, and until node650's first fix with
/// the emptied node list's storage as well (about 200 bytes more). How many
/// wait is the collector's clock, which runs on what script allocates: a
/// change that makes less garbage makes every one of them cost longer
/// (docs/lessons/debugging-a-kept-page-per-object-split-tells-holding-from-
/// pacing-in-one-console.md). Gecko frees the same storage in disconnect
/// (nsDOMMutationObserver::Disconnect: mReceivers.Clear(), whose array gives
/// its buffer back, xpcom/ds/nsTArray.h); Blink and WebKit erase each
/// registration from a hash set that shrinks to its least table.
///
/// V8 is told of it: its bytes join the Browser's DOM memory when it is made
/// and leave it when it is freed, once each, as the registrations on the
/// nodes do (runtime.BrowserScope.dom_memory) - what a wrapper was said to
/// hold when it was made is never asked again.
///
/// Script runs in none of the steps that read it: the notify step takes the
/// records out of the queue before it calls the callback, and takeRecords()
/// before it makes the sequence. So disconnect(), takeRecords() and observe()
/// inside the callback find nobody reading it.
const Observing = struct {
    /// Its first registration, while it is in a node's registered observer
    /// list: that node, whose life it is taken out before the end of
    /// (`nodeReleasedHook`, `unregisterFromNodes`). Null while it is in none,
    /// and the next registration takes it. An observer is registered on one
    /// node far more often than on more, and that registration was a block of
    /// the node's, made and freed for each observe() and disconnect(): 500 of
    /// the 14,600 instructions of constructing, observing and disconnecting
    /// one (node650, GitHub #650). Every further registration, and a transient
    /// one, is the node's still. Counted with the node's memory
    /// (NodeBase.linkRegisteredObserver), not in `told_bytes`.
    first_on: ?WeakNode = null,
    first: dom_module.node_base.ObserverRegistration = undefined,

    /// The nodes this observer is registered on - "a list of weak references
    /// to nodes". A node going away removes itself (through
    /// `dom.observer_registrations`); the slab generation in each reference
    /// covers the teardown sweep, which frees nodes and observers in no order.
    ///
    /// Spec: https://dom.spec.whatwg.org/#mutationobserver-node-list
    ///
    // What keeps an observer script no longer names (refcount step 8, the
    // cycle breakers): a node's registered observers are strong references
    // in the spec, and here they are EDGES - every node that lists this
    // observer's wrapper is kept by the walk where it visits that node
    // (dom.wrapper_tracing.traceNodeValues, engine.traceWrapperOf), as Blink's node
    // keeps MutationObserverRegistration's `Member<MutationObserver>
    // observer_` and WebKit's JSMutationObserverOwner answers "Reachable
    // from observed nodes" (MutationObserver::isReachableFromOpaqueRoots).
    // So an observer lives while a node it observes is reachable - in a
    // document, or held by script - and an observer, its callback and the
    // detached tree it observes, which keep one another, go together once
    // script holds none of them. Until step 8 the observer kept its own
    // wrapper while any node listed it (a pending-activity root): its
    // callback's closure kept its nodes, and nothing was ever freed before
    // the realm ended. Records waiting for delivery keep it too, as Blink's
    // HasPendingActivity (`!records_.empty()`) does: the agent's pending
    // mutation observers each hold a keep until notified
    // (dom.mutation_observer_algorithms).
    node_list: NodeList = .{},

    /// The observer's transient node set: the nodes that list a transient
    /// registered observer of this observer (DOM "remove" step 15), "a set
    /// of weak references to nodes" like the node list
    /// (https://dom.spec.whatwg.org/#mutationobserver-transient-node-set).
    /// Notify step 6.3 takes those registrations off again. Weak, not
    /// WebKit's HashSet<GCReachableRef<Node>> (MutationObserverRegistration
    /// m_transientRegistrationNodes): a transient registration lasts until
    /// the observer's next notify, which in Crane comes only with a record,
    /// so a strong hold would keep every removed subtree of an observer that
    /// records nothing; a removed node lives while anything in its tree is
    /// held (refcount decision D1) and takes itself off the set when it goes.
    transient_nodes: std.ArrayListUnmanaged(WeakNode) = .empty,

    /// Queue of pending mutation records. Its type is the mutation observer
    /// algorithms' (dom.observer_registrations), which reach it through
    /// `recordQueueOf`; the state is this observer's.
    record_queue: RecordQueue,

    /// Every attributeFilter this observer has registered and not yet
    /// replaced or disconnected. The registrations on the observed nodes
    /// borrow these lists; the observer owns them.
    attribute_filters: std.ArrayListUnmanaged([]const []const u8) = .empty,

    /// The observer's wrapper is kept by young-generation collections
    /// (engine.keepWrapperInYoungCollections; lane worlds2, queue 180, GitHub
    /// #112) while a node lists it: set when it is registered on a node
    /// (observe() step 8, a transient registration), cleared once its node
    /// list and its transient node set are both empty (disconnect(), a node
    /// it was registered on going away, the notify step taking its transient
    /// registrations off) - `setYoungKeep`. The walk keeps a registered
    /// observer only in a FULL collection's marking (the node's edge,
    /// `node_list`), so an observer script no longer names - its wrapper
    /// unmodified, a reference V8 may drop in a scavenge - was freed by a
    /// scavenge while a node still listed it, and its records were never
    /// delivered. While a node lists it, its wrapper is a root in every
    /// scavenge; a full collection still decides by the walk alone. The keep
    /// ends with the spec's: DOM 4.3 keeps an observer while a node's
    /// registered observer list names it, and a keep that outlived
    /// disconnect() kept every dropped observer through every scavenge until
    /// a full collection (perf_bench observers.mutation-construct: 4.3 times
    /// its base's peak memory). Records waiting for delivery keep the
    /// observer by the agent's pending mutation observers, not by this. Blink
    /// has no such step: MutationObserverRegistration's observer_ is a traced
    /// Member of the node, whatever the wrapper does.
    wrapper_kept_in_young_collections: bool = false,

    /// Whether the callback is a function whose code is a script's, made in
    /// the observer's realm: asked at the first delivery
    /// (`isOwnScriptFunction`).
    own_script_function: enum(u8) { unasked, no, yes } = .unasked,

    /// What V8 is told of the block (`Observing`'s comment).
    const told_bytes = runtime.ArenaAllocator.heldBytes(@sizeOf(Observing), @alignOf(Observing)) - @sizeOf(dom_module.node_base.ObserverRegistration);

    /// Take `registered`, one of `node`'s that is not transient, off its list.
    fn unregister(self: *Observing, node: *NodeBase, registered: *RegisteredObserver) void {
        if (registered != &self.first.registered) return node.removeRegisteredObserver(registered);
        node.unlinkRegisteredObserver(registered);
        self.first_on = null;
    }

    /// Whether it is its first registration, and has no memory beside its own:
    /// an observer that was told to observe a node and never heard of it.
    fn isOneRegistration(self: *const Observing) bool {
        comptime runtime.endKnowsFields(Observing, &.{ "first_on", "first", "node_list", "transient_nodes", "record_queue", "attribute_filters", "wrapper_kept_in_young_collections", "own_script_function" });
        return self.first_on != null and self.node_list.len == 1 and self.node_list.block_capacity == 0 and self.transient_nodes.capacity == 0 and
            self.record_queue.records.len == 0 and self.record_queue.records.block_capacity == 0 and self.attribute_filters.capacity == 0;
    }

    /// Whether no node lists the observer.
    fn isUnlisted(self: *const Observing) bool {
        return self.node_list.len == 0 and self.transient_nodes.items.len == 0;
    }

    /// Whether everything in it is empty but the filters, which only a
    /// registration uses.
    fn isIdle(self: *const Observing) bool {
        return self.isUnlisted() and self.record_queue.records.len == 0;
    }

    /// An owned copy of an `attributeFilter` sequence, kept until released.
    fn keepFilter(self: *Observing, allocator: std.mem.Allocator, filter: []const runtime.DOMString) ![]const []const u8 {
        const names = try allocator.alloc([]const u8, filter.len);
        var copied: usize = 0;
        errdefer {
            for (names[0..copied]) |name| allocator.free(name);
            allocator.free(names);
        }
        for (filter) |name| {
            names[copied] = try allocator.dupe(u8, name.asSlice());
            copied += 1;
        }
        try self.attribute_filters.append(allocator, names);
        return names;
    }

    /// Free one filter `keepFilter` returned, once no registration uses it.
    fn releaseFilter(self: *Observing, allocator: std.mem.Allocator, filter: []const []const u8) void {
        for (self.attribute_filters.items, 0..) |kept, i| {
            if (kept.ptr != filter.ptr) continue;
            freeFilter(allocator, kept);
            _ = self.attribute_filters.swapRemove(i);
            return;
        }
    }

    fn freeFilter(allocator: std.mem.Allocator, filter: []const []const u8) void {
        for (filter) |name| allocator.free(name);
        allocator.free(filter);
    }

    /// Free what it holds: the lists (not their nodes, which it never
    /// owned), the records still queued, and the filters. No node lists it.
    fn deinit(self: *Observing, allocator: std.mem.Allocator) void {
        invariant.assert(self.first_on == null, @src());
        self.node_list.deinit(allocator);
        self.transient_nodes.deinit(allocator);
        self.record_queue.deinit();
        for (self.attribute_filters.items) |kept| freeFilter(allocator, kept);
        self.attribute_filters.deinit(allocator);
    }
};

/// An observer's node list. Its first node is in the block itself: an
/// observer is registered on one node far more often than on more, and that
/// one costs no allocation of its own. In no order (the spec's list is walked
/// whole, each node on its own). No step keeps a pointer to an entry past a
/// change of the list.
const NodeList = infra.FirstInPlaceList(WeakNode);

/// Take every entry that names `node` off `list`.
fn forgetNode(list: *NodeList, node: *const runtime.Instance) void {
    var i: usize = 0;
    while (i < list.len) {
        if (list.items()[i].instance == node) _ = list.swapRemove(i) else i += 1;
    }
}

/// The observer's internal state, by value in its own State
/// (runtime.OwnState; node650, GitHub #650).
const Registry = runtime.OwnState(State, InternalState);

/// A live observer's: made in init, there until deinit.
fn getInternal(instance: *runtime.Instance) *InternalState {
    return Registry.get(instance).?;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // A node going away reaches its observers through this hook. Installed
    // before this observer can register anywhere.
    dom_module.observer_registrations.install(.{
        .node_released = &nodeReleasedHook,
        .transient_added = &transientAddedHook,
        .record_queue = &recordQueueOf,
        .creation_index = &creationIndexOf,
        .notify = &notify,
    });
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

    const internal = try Registry.create(instance);
    internal.* = .{};
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    if (Registry.get(instance)) |internal| {
        // Nothing may name this observer once it is gone: not a node it is
        // registered on, not the agent's pending mutation observers.
        if (internal.observing) |observing| unregisterFromNodes(instance, observing);
        // Off the agent's pending mutation observers, and the keep that
        // membership held, if any (dom.mutation_observer_algorithms).
        dom_module.mutation_observer_algorithms.forgetObserver(instance);
        endObserving(instance, internal);
        internal.callback.release();
        internal.callback = InternalState.no_callback;
        // Its bytes go back with the State block, after this chain.
        Registry.remove(instance);
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// DOM §7.1 - new MutationObserver(callback)
///
/// Constructs a MutationObserver and sets its callback to callback.
/// The callback is invoked with a list of MutationRecord objects as first
/// argument and the constructed MutationObserver object as second argument.
pub fn call_constructor(instance: *runtime.Instance, callback: callbacks.MutationCallback) !void {
    // The generated constructor made `instance` (WebIDL 3.7.1 step 1.8)
    // and frees it whole when a step fails (lane ctor1).
    start(instance, callback);
}

/// `new MutationObserver(callback)`, answered from the call's own words
/// (engines/v8 direct_members.zig `tryConstruct`): what `call_constructor`
/// makes for it.
pub fn direct_constructor(realm: runtime.Context, callback: callbacks.MutationCallback) error{AskGeneric}!*runtime.Instance {
    const instance = MutationObserver.init(realm.allocator, realm) catch return error.AskGeneric;
    start(instance, callback);
    return instance;
}

/// The constructor steps, for a new observer.
fn start(instance: *runtime.Instance, callback: callbacks.MutationCallback) void {
    // "Set this's callback to callback": the binding hands the converted
    // function over, and the observer keeps it (OWNED) with its callback
    // context.
    const internal = getInternal(instance);
    // A traced hold (refcount step 8): the observer's wrapper's anchor keeps
    // it once the binding wraps `this`; until then the call's argument does.
    internal.callback = callback.keepTraced();

    // Steps 2-3: "Set this's creation index to this's relevant agent's
    // mutation observer counter. Increase this's relevant agent's mutation
    // observer counter by 1."
    internal.creation.index = @intCast(dom_module.mutation_observer_algorithms.takeCreationIndex(instance.ctx));
}

/// DOM §7.1 - MutationObserver.observe(target, options)
///
/// Instructs the user agent to observe a given target (a node) and report
/// any mutations based on the criteria given by options (an object).
///
/// Spec: https://dom.spec.whatwg.org/#dom-mutationobserver-observe
pub fn call_observe(instance: *runtime.Instance, target: *runtime.Instance, options: webidl.Opt(dictionaries.MutationObserverInit)) anyerror!void {
    log.debug("[MO_OBSERVE] call_observe ENTRY: instance={*}, target={*}\n", .{ instance, target });

    const internal = getInternal(instance);

    // Get the options value, using defaults if not passed
    const opts = if (options.was_passed) options.value else dictionaries.MutationObserverInit{};
    var reg_options = optionsOf(&opts) orelse return error.TypeError;

    // Get the target node's NodeBase via instance_bridge for registering the
    // observer. Not a node with a tree position: there is nothing to register
    // on. (Every node made through the WebIDL layer has its Instance beside
    // its NodeBase; a WeakRef has nothing else to compare.)
    const nodebase = instance_bridge.getNodeBase(@ptrCast(target)) orelse return;
    const weak_target = WeakNode.of(nodebase) orelse return;

    const observing = try ensureObserving(instance, internal);
    // An observe() that failed registered nothing.
    errdefer endObservingIfIdle(instance, internal);

    // The filter's strings belong to the binding and die with this call; the
    // registration keeps the observer's own copy. The observer tracks every
    // copy, so one a failed registration never used is still freed by
    // disconnect() or the observer's teardown.
    if (opts.attributeFilter) |filter| reg_options.attribute_filter = try observing.keepFilter(runtime.allocatorOf(instance), filter);
    try register(instance, observing, weak_target, reg_options);
}

/// observe(target, options) whose options are plain data with no filter among
/// them, answered from the call's own words (engines/v8 direct_members.zig
/// `tryWriteNodeWith`): the TypeErrors of steps 3 to 6 are `call_observe`'s to
/// throw.
pub fn direct_observe(object: dom_module.ToWrite(State), target: *NodeBase, options: *const dictionaries.MutationObserverInit) error{AskGeneric}!void {
    if (Registry.ofState(object.state) == null or options.attributeFilter != null) return error.AskGeneric;
    const internal = &object.state._embedded;
    const reg_options = optionsOf(options) orelse return error.AskGeneric;
    const weak_target = WeakNode.of(target) orelse return error.AskGeneric;
    const observing = ensureObserving(object.instance, internal) catch return error.AskGeneric;
    register(object.instance, observing, weak_target, reg_options) catch {
        // Nothing was registered.
        endObservingIfIdle(object.instance, internal);
        return error.AskGeneric;
    };
}

/// Steps 1 to 6 of observe(): what a registration has of `opts`, but for the
/// filter's names. Null for options that a step throws a TypeError for.
fn optionsOf(opts: *const dictionaries.MutationObserverInit) ?RegisteredObserver.Options {
    // Step 1: If either options["attributeOldValue"] or options["attributeFilter"]
    // exists, and options["attributes"] does not exist, then set
    // options["attributes"] to true.
    var normalized_attributes = opts.attributes;
    if ((opts.attributeOldValue != null or opts.attributeFilter != null) and
        opts.attributes == null)
    {
        normalized_attributes = true;
    }

    // Step 2: If options["characterDataOldValue"] exists and
    // options["characterData"] does not exist, then set
    // options["characterData"] to true.
    var normalized_characterData = opts.characterData;
    if (opts.characterDataOldValue != null and opts.characterData == null) {
        normalized_characterData = true;
    }

    // Step 3: If none of options["childList"], options["attributes"], and
    // options["characterData"] is true, then throw a TypeError.
    const childList = opts.childList orelse false;
    const attributes = normalized_attributes orelse false;
    const characterData = normalized_characterData orelse false;

    if (!childList and !attributes and !characterData) return null;

    // Step 4: If options["attributeOldValue"] is true and options["attributes"]
    // is false, then throw a TypeError.
    if ((opts.attributeOldValue orelse false) and !attributes) return null;

    // Step 5: If options["attributeFilter"] is present and options["attributes"]
    // is false, then throw a TypeError.
    if (opts.attributeFilter != null and !attributes) return null;

    // Step 6: If options["characterDataOldValue"] is true and
    // options["characterData"] is false, then throw a TypeError.
    if ((opts.characterDataOldValue orelse false) and !characterData) return null;

    return .{
        .child_list = childList,
        .attributes = attributes,
        .character_data = characterData,
        .subtree = opts.subtree orelse false,
        .attribute_old_value = opts.attributeOldValue orelse false,
        .character_data_old_value = opts.characterDataOldValue orelse false,
        .attribute_filter = null,
    };
}

/// Steps 7 and 8 of observe(), of `target`, by the observer whose block is
/// `observing`, which owns the filter of `reg_options`. An error registered
/// nothing.
fn register(instance: *runtime.Instance, observing: *Observing, target: WeakNode, reg_options: RegisteredObserver.Options) error{OutOfMemory}!void {
    const nodebase = target.ptr;
    const allocator = runtime.allocatorOf(instance);

    // Step 7: For each registered of target's registered observer list,
    // if registered's observer is this, update its options
    const instance_ptr: *anyopaque = @ptrCast(instance);
    var entries = nodebase.registeredObservers();
    while (entries.next()) |registered| {
        // Check if this registered observer belongs to this
        // MutationObserver. A transient one is not "registered" in
        // this sense: it is a copy that lasts until the next notify,
        // and Blink and Gecko keep them out of this lookup too, so
        // re-observing a removed node registers it for good.
        if (registered.transient_source != null) continue;
        if (handles.mutationObserverToAnyopaque(registered.observer) != instance_ptr) continue;
        // Step 7.1: "For each node of this's node list, remove all
        // transient registered observers whose source is registered
        // from node's registered observer list." They sit on the nodes
        // removed from under target, never on target's own list.
        removeTransientsWhere(instance, observing, nodebase);
        // Step 7.2: "Set registered's options to options" - in place:
        // the registration keeps its place in the list (WebKit's
        // MutationObserverRegistration::resetObservation). The target is on
        // the node list since the registration was made.
        const replaced_filter = registered.options.attribute_filter;
        registered.observer_generation = runtime.SlabAllocator.generationOf(instance);
        registered.options = reg_options;
        if (replaced_filter) |filter| observing.releaseFilter(allocator, filter);
        return;
    }

    // Step 8: If not found, append a new registered observer, and "append a
    // weak reference to target to this's node list" - whose room is made
    // first, so a registration no list names is never left behind: it would
    // borrow a filter this observer frees without it. The list does not name
    // target yet: a node is on it exactly while it lists a registration that
    // is not transient.
    try observing.node_list.ensureUnusedCapacity(allocator, 1);
    const registration: RegisteredObserver = .{
        .observer = handles.anyopaqueToMutationObserver(@ptrCast(instance)).?,
        .observer_generation = runtime.SlabAllocator.generationOf(instance),
        .options = reg_options,
    };
    if (observing.first_on == null) {
        observing.first = .{ .registered = registration };
        try nodebase.linkRegisteredObserver(&observing.first);
        observing.first_on = target;
    } else _ = try nodebase.appendRegisteredObserver(registration);
    // Checked where Crane is built in Debug (its tests, the bug-finding WPT
    // run), since observe() asks the node's registrations, not this list.
    if (comptime @import("builtin").mode == std.builtin.OptimizeMode.Debug) {
        for (observing.node_list.items()) |listed| invariant.assert(!namesNode(listed, target.instance), @src());
    }
    observing.node_list.appendAssumeCapacity(target);
    // Registered: the walk keeps this observer from the target
    // (dom.wrapper_tracing.traceNodeValues) in a full
    // collection, and its wrapper is kept by young ones from its
    // first registration (`wrapper_kept_in_young_collections`).
    dom_module.wrapper_tracing.noteNodeHoldsValues(nodebase);
    setYoungKeep(instance, observing, true);
}

/// The observer's block (`Observing`), made if it has none; V8 is told of it.
/// Among the blocks a node links (runtime.satelliteAllocatorOf), as every
/// registration is: its first one is in it.
fn ensureObserving(instance: *runtime.Instance, internal: *InternalState) error{OutOfMemory}!*Observing {
    if (internal.observing) |observing| return observing;
    const scope = runtime.BrowserScope.ofInstance(instance);
    const observing = try scope.satelliteAllocator().create(Observing);
    observing.* = .{ .record_queue = .{ .allocator = scope.allocator } };
    scope.dom_memory.add(Observing.told_bytes);
    internal.observing = observing;
    return observing;
}

/// Free the observer's block, if it has one, with whatever it still holds,
/// and tell V8. No node may list the observer (`unregisterFromNodes`): its
/// registrations borrow the block's filters. Taken off the observer first:
/// letting the queued records and their targets go frees other objects.
fn endObserving(instance: *runtime.Instance, internal: *InternalState) void {
    const observing = internal.observing orelse return;
    internal.observing = null;
    const scope = runtime.BrowserScope.ofInstance(instance);
    observing.deinit(scope.allocator);
    scope.satelliteAllocator().destroy(observing);
    scope.dom_memory.sub(Observing.told_bytes);
}

/// `endObserving` once nothing is left to observe or to deliver: after every
/// step that empties a list or the queue.
fn endObservingIfIdle(instance: *runtime.Instance, internal: *InternalState) void {
    const observing = internal.observing orelse return;
    if (observing.isIdle()) endObserving(instance, internal);
}

/// Remove every registration whose observer is `instance` from the nodes in
/// its node list that are still alive, and empty the list. The first step of
/// disconnect(), and the observer's own teardown.
fn unregisterFromNodes(instance: *runtime.Instance, observing: *Observing) void {
    const instance_ptr: *anyopaque = @ptrCast(instance);
    for (observing.node_list.items()) |weak| {
        const nodebase = liveNode(weak) orelse continue;
        var entries = nodebase.registeredObservers();
        while (entries.next()) |registered| {
            if (handles.mutationObserverToAnyopaque(registered.observer) == instance_ptr) {
                observing.unregister(nodebase, registered);
            }
        }
    }
    observing.node_list.len = 0;
    // Still in a node's list: the bridge has forgotten that node and it has not
    // let go of its registrations yet, or it is gone without having done so (a
    // Browser's final sweep frees nodes and observers in no order).
    leaveFirst(observing);
    // And the transient copies, which borrow this observer's attribute
    // filters: Blink's disconnect clears them with the registrations.
    removeTransientsWhere(instance, observing, null);
}

/// Take the registration in the block out of its node's list, if it is in one
/// and the node is there.
fn leaveFirst(observing: *Observing) void {
    const weak = observing.first_on orelse return;
    if (runtime.SlabAllocator.generationOf(weak.instance) == weak.generation) observing.unregister(weak.ptr, &observing.first.registered);
    observing.first_on = null;
}

/// Take this observer's transient registered observers - those whose source
/// is `source`, or all of them when it is null - off the nodes that list
/// them.
fn removeTransientsWhere(instance: *runtime.Instance, observing: *Observing, source: ?*const anyopaque) void {
    if (observing.transient_nodes.items.len == 0) return;
    var kept: usize = 0;
    for (observing.transient_nodes.items) |weak| {
        const nodebase = liveNode(weak) orelse continue;
        if (removeTransientsOf(instance, nodebase, source)) {
            observing.transient_nodes.items[kept] = weak;
            kept += 1;
        }
    }
    observing.transient_nodes.shrinkRetainingCapacity(kept);
}

/// `removeTransientsWhere` for the one node `nodebase`; whether it still
/// lists a transient registered observer of this observer.
fn removeTransientsOf(instance: *runtime.Instance, nodebase: *NodeBase, source: ?*const anyopaque) bool {
    const instance_ptr: *anyopaque = @ptrCast(instance);
    var still_listed = false;
    var entries = nodebase.registeredObservers();
    while (entries.next()) |registered| {
        if (registered.transient_source == null) continue;
        if (handles.mutationObserverToAnyopaque(registered.observer) != instance_ptr) continue;
        if (source == null or registered.transient_source == source) {
            nodebase.removeRegisteredObserver(registered);
        } else still_listed = true;
    }
    return still_listed;
}

/// `dom.observer_registrations`: DOM "remove" step 15 appended a transient
/// registered observer of this observer to `node`'s list.
fn transientAddedHook(observer: *runtime.Instance, generation: u64, node: *runtime.Instance) void {
    if (runtime.SlabAllocator.generationOf(observer) != generation) return;
    const internal = Registry.get(observer) orelse return;
    const nodebase = instance_bridge.getNodeBase(@ptrCast(node)) orelse return;
    // It copies a registration of this observer, so the observer has a block.
    const remembering: ?*Observing = if (internal.observing) |observing|
        (if (rememberTransient(runtime.allocatorOf(observer), observing, nodebase, node)) observing else null)
    else
        null;
    const observing = remembering orelse {
        // Out of memory: a transient registration the observer does not know
        // would outlive the filter it borrows, so there is none.
        _ = removeTransientsOf(observer, nodebase, null);
        return;
    };
    // The node keeps the observer it lists now (the walk's
    // traceNodeValues).
    dom_module.wrapper_tracing.noteNodeHoldsValues(nodebase);
    setYoungKeep(observer, observing, true);
}

/// Put `node` in the transient node set, once; false when it cannot be.
fn rememberTransient(allocator: std.mem.Allocator, observing: *Observing, nodebase: *NodeBase, node: *const runtime.Instance) bool {
    for (observing.transient_nodes.items) |weak| {
        if (namesNode(weak, node)) return true;
    }
    const weak = WeakNode.of(nodebase) orelse return false;
    observing.transient_nodes.append(allocator, weak) catch return false;
    return true;
}

/// Keep, or stop keeping, the observer's wrapper through young-generation
/// collections (`Observing.wrapper_kept_in_young_collections`): one engine
/// call per change, none when it is already so.
fn setYoungKeep(instance: *runtime.Instance, observing: *Observing, keep: bool) void {
    if (observing.wrapper_kept_in_young_collections == keep) return;
    engine.keepWrapperInYoungCollections(instance, keep);
    observing.wrapper_kept_in_young_collections = keep;
}

/// After a step that took registrations of the observer away: the keep ends
/// once no node lists it, and its block goes once no record waits either.
fn settleRegistrations(instance: *runtime.Instance, internal: *InternalState) void {
    const observing = internal.observing orelse return;
    if (!observing.isUnlisted()) return;
    setYoungKeep(instance, observing, false);
    endObservingIfIdle(instance, internal);
}

/// Whether `weak` still names `instance`: the same Instance, at the slab
/// generation it was taken at. A field compare, not WeakRef.get's walk to
/// the root: a list entry is taken off by its node's teardown.
fn namesNode(weak: WeakNode, instance: *const runtime.Instance) bool {
    return weak.instance == instance and runtime.SlabAllocator.generationOf(weak.instance) == weak.generation;
}

/// The tree node `weak` names while its node lives - by the slab generation,
/// then through the instance bridge, which forgets a node in Node.deinit
/// before its NodeBase is freed (the net a teardown sweep's order needs:
/// docs/lessons/debugging-a-nodes-slab-generation-can-outlive-its-nodebase.md).
fn liveNode(weak: WeakNode) ?*NodeBase {
    if (runtime.SlabAllocator.generationOf(weak.instance) != weak.generation) return null;
    return instance_bridge.getNodeBase(@ptrCast(@constCast(weak.instance)));
}

/// `dom.observer_registrations`: `node` is going away while this observer is
/// registered on it. Forget it; with no node left, stop holding itself.
///
/// `registered`, by which it was, is out of the node's list: whether it is in
/// this observer's block, which may be gone when this returns. An observer that
/// was freed first took that one out of its node's list itself
/// (`unregisterFromNodes`), so what a node still lists of one is the node's.
fn nodeReleasedHook(observer: *runtime.Instance, generation: u64, node: *runtime.Instance, registered: *const RegisteredObserver) bool {
    // The teardown sweep may have freed the observer first.
    if (runtime.SlabAllocator.generationOf(observer) != generation) return false;
    const internal = Registry.get(observer) orelse return false;

    const observing = internal.observing orelse return false;
    const own = registered == &observing.first.registered;
    if (own) observing.first_on = null;
    forgetNode(&observing.node_list, node);
    var i: usize = 0;
    while (i < observing.transient_nodes.items.len) {
        if (observing.transient_nodes.items[i].instance == node) {
            _ = observing.transient_nodes.swapRemove(i);
            continue;
        }
        i += 1;
    }
    // A node's teardown (Node.releaseNodeBase, through
    // dom.observer_registrations.releaseList): a deferred teardown slice or
    // a collected wrapper's finalizer at the agent's safe point - never
    // inside the collector - or the Browser's final sweep, after the engine
    // is gone, where the engine operation does nothing. The registration the
    // node is about to free may borrow a filter that goes here: freeing one
    // reads none (NodeBase.freeRegisteredObserver).
    settleRegistrations(observer, internal);
    return own;
}

/// DOM §7.1 - MutationObserver.disconnect()
///
/// Stops observer from observing any mutations. Until the observe() method
/// is used again, observer's callback will not be invoked.
///
/// Spec: https://dom.spec.whatwg.org/#dom-mutationobserver-disconnect
pub fn call_disconnect(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);

    // It observes nothing and holds no record: there is nothing to end.
    const observing = internal.observing orelse return;

    // Step 1: "For each node of this's node list, remove any registered
    // observer from node's registered observer list for which this is the
    // observer."
    unregisterFromNodes(instance, observing);

    // No node lists it.
    setYoungKeep(instance, observing, false);

    // Step 2: "Empty this's record queue" - with the block (`Observing`),
    // which nothing uses now: no registration is left, not a transient one
    // either, to use a filter, and the records still queued are this
    // observer's to free.
    endObserving(instance, internal);
}

/// DOM §7.1 - MutationObserver.takeRecords()
///
/// Empties the record queue and returns what was in there.
///
/// Spec: https://dom.spec.whatwg.org/#dom-mutationobserver-takerecords
pub fn call_takeRecords(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance);

    // Step 1: Let records be a clone of this's record queue.
    // Step 2: Empty this's record queue.
    // Together a move.
    var taken: RecordQueue = if (internal.observing) |observing| observing.record_queue.take() else .{ .allocator = runtime.allocatorOf(instance) };
    // The list's memory alone: the records are the script's.
    defer taken.records.deinit(taken.allocator);
    // An observer no node lists needs its block no more.
    endObservingIfIdle(instance, internal);
    const records: []const *runtime.Instance = taken.records.items();
    // Traced from the observer until the sequence holds them (P6).
    internal.delivering = &records;
    defer internal.delivering = null;

    // Step 3: Return records - as a sequence<MutationRecord>, an Array of the
    // current realm. Wrapping hands each record to the engine, exactly as
    // `invokeCallback` does for the callback's first argument; the wrapper
    // cache owns them from here.
    const array = engine.createSequenceOfPlatformObjects(engine.currentRealm() orelse instance.ctx, records) catch |err| {
        freeUnwrapped(records);
        return err;
    };
    // OWNED: the binding takes it.
    return array.take();
}

/// takeRecords(), a direct member (codegen direct_members.zig). The records are wrapped where they are, in the queue, which
/// traces them until the Array holds each; then it is emptied (`recordsTaken`). No script runs in between, so none joins them.
pub fn direct_takeRecords(object: dom_module.WithState(State), list: *dom_module.CallObjects) error{AskGeneric}!void {
    const internal = Registry.ofState(object.state) orelse return error.AskGeneric;
    // An observer that observes nothing and has no record.
    const observing = internal.observing orelse return;
    list.items = observing.record_queue.records.constItems();
    list.owner = @constCast(object.instance);
    list.taken = &recordsTaken;
}

/// Steps 1 and 2 of takeRecords() by `instance`, whose records are script's now: the wrapper cache owns them.
fn recordsTaken(instance: *runtime.Instance) void {
    const internal = getInternal(instance);
    const observing = internal.observing orelse return;
    // The list's memory alone.
    observing.record_queue.records.clearAndFree(observing.record_queue.allocator);
    // An observer no node lists needs its block no more.
    endObservingIfIdle(instance, internal);
}

// ============================================================================
// Internal methods (for mutation algorithms)
// ============================================================================

/// dom.observer_registrations: this observer's creation index, which "notify
/// mutation observers" step 2 orders the pending observers by.
fn creationIndexOf(instance: *runtime.Instance) u64 {
    return getInternal(instance).creation.index;
}

/// dom.observer_registrations: this observer's record queue, which "queue a
/// mutation record" enqueues to and "notify mutation observers" empties.
/// Null for an observer that observes nothing and holds no record.
fn recordQueueOf(instance: *runtime.Instance) ?*RecordQueue {
    const internal = getInternal(instance);
    const observing = internal.observing orelse return null;
    internal.creation.was_queued = true;
    return &observing.record_queue;
}

/// `dom.observer_registrations`: "notify mutation observers" steps 6.1 to 6.4
/// for this observer. The algorithm keeps it until its callback has returned.
///
/// Spec: https://dom.spec.whatwg.org/#notify-mutation-observers
fn notify(instance: *runtime.Instance) !void {
    const internal = getInternal(instance);
    // None: it was disconnected after it joined the pending observers.
    const observing = internal.observing orelse return;
    // Step 6.1: "Let records be a clone of mo's record queue." Step 6.2:
    // "Empty mo's record queue." Together a move: the queue's list is taken
    // whole, which allocates nothing. (A clone appended `catch continue`: out
    // of memory, a record left the queue without reaching the clone, and was
    // neither delivered nor freed.)
    var taken = observing.record_queue.take();
    // Empty once its records are delivered: only the list's memory.
    defer taken.records.deinit(taken.allocator);
    // Step 6.3: "For each node of mo's node list, remove all transient
    // registered observers whose observer is mo from node's registered
    // observer list."
    removeTransientsWhere(instance, observing, null);
    settleRegistrations(instance, internal);
    // Step 6.4: "If records is not empty, then invoke mo's callback with
    // « records, mo » and "report", and with callback this value mo."
    const records = taken.records.items();
    if (records.len != 0) try invokeCallback(instance, internal, records);
}

/// Step 6.4 for `records`, which are taken: wrapped, they are the wrapper
/// cache's; not, they are freed here, whatever the call came to.
fn invokeCallback(instance: *runtime.Instance, internal: *InternalState, records: []const *runtime.Instance) !void {
    const realm = instance.ctx;
    const allocator = runtime.allocatorOf(instance);

    // No callback - clean up records.
    // A collected callback (no trace reached its observer) delivers nothing.
    const traced = internal.callback;
    if (traced.hold.isEmpty()) {
        for (records) |record| runtime.Instance.deinit(record);
        return;
    }
    // BORROWED from the hold, which outlives the call (the observer is
    // pending, and the call retains what it invokes).
    var callback = traced.asFunction();
    // Most often a script's function of the observer's own realm: neither can
    // change for a function (engine.CallbackFunction.script_function). For any
    // other the realm is a hint, which the engine confirms.
    callback.realm = realm;
    callback.script_function = isOwnScriptFunction(internal, realm, callback.function.value);
    // "Notify mutation observers" keeps each observer until its callback has
    // returned (dom.mutation_observer_algorithms), and uses nothing of it
    // after that but what this call does.
    callback.this_rooted = true;

    // The records are handed to the generated invoker, which makes them a
    // sequence<MutationRecord> in the callback's realm and world (WebIDL
    // invoke steps 5 and 10) - each wrap hands a record to its wrapper cache.
    // After the call, on every path, the records nothing wrapped are freed
    // (dom.callback_sequences.HandedObjects); a failed wrap fails the call.
    var handed: dom_module.callback_sequences.HandedObjects = undefined;
    handed.init(allocator, records) catch |err| {
        dom_module.callback_sequences.HandedObjects.freeAllUnhanded(records);
        return err;
    };
    defer handed.end();
    // Traced from the observer while the invoker converts them (P6): a
    // collection a wrap starts finds them nowhere else. Cleared before
    // `handed.end()` frees what is left.
    const delivered = records;
    internal.delivering = &delivered;
    defer internal.delivering = null;

    // Step 6.4: "invoke mo's callback with « records, mo », "report", and
    // mo" - the observer is the callback this value as well as its second
    // argument. What the callback throws is reported for the global of its
    // associated realm, and does not stop the other observers.
    const returned = try callbacks.call.MutationCallback.invoke(realm, &callback, .{ .value = .{ .instance = instance } }, .{
        .mutations = records,
        .observer = instance,
    }, .{ .report = .{ .report = reportException, .host = realm } }, allocator);
    switch (returned) {
        .normal => |held| held.release(allocator),
        .throw => |thrown| thrown.release(),
    }
}

/// Whether the observer's callback is a function whose code is a script's,
/// made in the observer's realm: asked of the engine once while it observes.
fn isOwnScriptFunction(internal: *InternalState, realm: runtime.Context, callback: runtime.JSValue) bool {
    const observing = internal.observing orelse return askOwnScriptFunction(realm, callback);
    if (observing.own_script_function == .unasked) observing.own_script_function = if (askOwnScriptFunction(realm, callback)) .yes else .no;
    return observing.own_script_function == .yes;
}

fn askOwnScriptFunction(realm: runtime.Context, callback: runtime.JSValue) bool {
    return engine.isScriptFunction(callback) and engine.functionRealm(callback) == realm;
}

/// After a sequence of `records` could not be made: free the records it did
/// not wrap. Wrapping goes record by record, and a record wrapped before the
/// failure is the wrapper cache's, which frees it with its wrapper - freeing
/// it here too was a double free (lane leaks6).
fn freeUnwrapped(records: []const *runtime.Instance) void {
    for (records) |record| {
        if (!engine.hasWrapper(record)) runtime.Instance.deinit(record);
    }
}

/// HTML "report an exception" for the global of the realm the engine names -
/// the callback's associated realm - or else the observer's (`host`).
fn reportException(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
    const observer_realm: runtime.Context = @ptrCast(@alignCast(host orelse return));
    const realm = info.realm orelse observer_realm;
    const record = realm.getRealm() orelse return;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    // Step 2's error information is the engine's, extracted where the
    // exception was thrown: a thrown value that is not an Error carries no
    // position of its own to extract it from again.
    const extracted: runtime.ErrorInfo = .{
        .message = info.message,
        .filename = info.filename,
        .lineno = info.lineno,
        .colno = info.colno,
        .error_value = if (info.error_value == .undefined) null else info.error_value,
        .muted = info.muted,
    };
    _ = @import("html").report_exception.reportErrorInfo(global, &extracted, .{});
}
