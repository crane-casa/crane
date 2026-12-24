//! Implementation for IntersectionObserver interface
//!
//! Spec: https://w3c.github.io/IntersectionObserver/#intersection-observer-interface
//!
//! IntersectionObserver provides a way to asynchronously observe changes in the
//! intersection of a target element with an ancestor element or with a top-level
//! document's viewport.

const std = @import("std");
const sorting = @import("sorting");
const log = std.log.scoped(.intersection_observer);
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const IntersectionObserver = interfaces.IntersectionObserver;
const same_object = @import("dom").same_object;
const dom = @import("dom");
const infra = @import("infra");
const margin = dom.intersection_margin;
const clock = @import("clock");
const browser_object_lists = @import("dom").browser_object_lists;

pub const State = IntersectionObserver.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
    TypeError,
    SyntaxError,
};

/// Observation state for a single target
const Observation = struct {
    /// The target, weakly: [[ObservationTargets]] does not keep an element
    /// alive, and one that is collected is no longer observed. Its slab
    /// generation says whether it is still the element it was taken on.
    target: same_object.Link,
    /// Previous threshold index (for detecting threshold crossings)
    previous_threshold_index: i32 = -1,
    /// Previous isIntersecting state
    previous_is_intersecting: bool = false,
};

/// Internal state for IntersectionObserver. What it keeps allocated is in
/// `runtime.allocatorOf` its instance, and its realm is the instance's `ctx`:
/// every observer a page makes keeps these bytes until a collection, so it
/// keeps no copy of either (node650, GitHub #650).
///
/// Kept by value in the observer's own State (runtime.OwnState; node650,
/// GitHub #650): no block of its own, as Blink and WebKit keep these in the
/// IntersectionObserver object itself.
pub const InternalState = struct {
    /// runtime.FlattenedState's `_embedded`: the observer's State holds it.
    pub const embedded_in_state = true;

    /// [[callback]]: the IntersectionObserverCallback value, OWNED -
    /// released in deinit - a TRACED hold (engine.TracedHold; refcount step
    /// 8, decision D7): the observer's holder anchor keeps it
    /// (`traceHeldNodes`), so a callback that closes over its observer keeps
    /// it no longer than the observer's own liveness rule does
    /// (`kept_alive`, the spec's "remain alive until ... not observing any
    /// targets"). Blink traces it from the observer
    /// (IntersectionObserver::Trace -> callback_); strong on an engine with
    /// no traced values.
    callback: ?engine.TracedCallback = null,

    /// [[ObservationTargets]], each with its registration's state. The first
    /// one is in place: an observer that observes one element, as most do,
    /// allocates nothing for it. No step keeps a pointer to an entry past a
    /// change of the list.
    observations: infra.FirstInPlaceList(Observation) = .{},

    /// Queue of pending IntersectionObserverEntry instances
    queued_entries: std.ArrayListUnmanaged(*runtime.Instance) = .empty,

    /// Entries taken out of the queue that are being wrapped for script
    /// (takeRecords(), the callback's queue): traced from here until the
    /// sequence holds them (`traceHeldNodes`). Empty outside that step.
    delivering: []const *runtime.Instance = &.{},

    /// Parsed threshold values (sorted). One is in place: the default list,
    /// a single 0, is no allocation.
    thresholds: infra.FirstInPlaceList(f64) = .{},

    /// The `thresholds` attribute's frozen array was made (on the first
    /// read) and is kept, so every read returns the same array: the list
    /// never changes after construction. Kept by an edge from the observer's
    /// wrapper (`thresholds_slot`, engine.traceValue), never a root.
    has_thresholds_array: bool = false,

    /// The observer keeps its own wrapper (engine.keepPlatformObjectAlive)
    /// while it observes anything: ONE keep, taken when its first target is
    /// observed and released when its last goes - the keep is counted, so a
    /// keep per observe() would hold the observer until its realm ended.
    kept_alive: bool = false,

    /// [[rootMargin]] and [[scrollMargin]] (top, right, bottom, left -
    /// whole pixels or percentages, as "parse a margin" left them), in a
    /// block made only when the constructor was given a margin that is not
    /// "0px": null is both at margin.zero, which the getters then read.
    /// OWNED, freed by `deinit` - every path that frees this state, the
    /// constructor's own failure after it made the block included.
    ///
    /// Why a block: every observer keeps the field, and a page that makes
    /// and drops observers by the thousand holds what each costs until a
    /// collection. With two Margins inline (80 bytes, 64 on main before lane
    /// bind1's 3a) perf_bench observers.intersection-construct - 20,000
    /// observers with no options - reached a collection-length iteration in
    /// 5 of its 10 iterations where main reached it in 4, in every launch
    /// (lane bind1 B5 3a, 2026-11-25).
    margins: ?*MarginPair = null,

    /// Minimum delay between notifications in milliseconds
    delay: i32 = 0,

    /// Whether to compute visibility
    track_visibility: bool = false,

    /// The root the constructor was given - an Element or a Document - or
    /// nothing for an implicit root observer. A WEAK link (a pointer and
    /// the slab generation it was taken at, read through
    /// dom.refcount.weakLinkLive - the document registries' link): the
    /// observer does not keep its root, and `root` reads null once the root
    /// was collected.
    ///
    /// That is what Chrome and Safari do (golden rule 2: two of three; read
    /// 2026-11-24). Blink: `UntracedMember<Node> root_` - "We use
    /// UntracedMember<> here to do custom weak processing" - with `Node*
    /// root() const { return root_.Get(); }` (third_party/blink/renderer/
    /// core/intersection_observer/intersection_observer.h); Chrome 157 with
    /// gc() exposed answers null for `observer.root` once nothing else holds
    /// the root, even while the observer observes one of its children
    /// (probe tmp/probes/bind1-nullmember/report-g3.txt). WebKit:
    /// `WeakPtr<ContainerNode, WeakPtrImplWithEventTargetData> m_root`,
    /// `root() const { return m_root.get(); }` and `rootDestroyed()`
    /// (Source/WebCore/page/IntersectionObserver.h; Safari exposes no gc()
    /// and the probe could not make it collect, so this is its source, not
    /// a measurement). Firefox differs: `RefPtr<nsINode> mRoot`
    /// (dom/base/DOMIntersectionObserver.h), strong and cycle-collected, so
    /// its `root` never reads null - also from its source: the probe cannot
    /// force a collection there either. Source evidence stands in where a
    /// probe cannot collect (the integrator, 2026-11-24). The spec says only
    /// "the root provided to the IntersectionObserver constructor".
    ///
    /// The link is kept as its two halves - the pointer, null for no root,
    /// and the generation - in 16 bytes where a `?same_object.Link` takes
    /// 24: every observer has the field (perf_bench
    /// observers.intersection-construct, lane bind1 B5 3a).
    root: ?*runtime.Instance = null,
    root_generation: u64 = 0,

    pub const MarginPair = struct {
        root: margin.Margins,
        scroll: margin.Margins,
    };

    fn rootMargin(self: *const InternalState) margin.Margins {
        return if (self.margins) |pair| pair.root else margin.zero;
    }

    fn scrollMargin(self: *const InternalState) margin.Margins {
        return if (self.margins) |pair| pair.scroll else margin.zero;
    }

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        if (self.callback) |callback| callback.release();
        self.callback = null;

        // Clear observations (don't free targets, we don't own them)
        self.observations.deinit(allocator);

        // Free queued entries we own
        for (self.queued_entries.items) |entry| {
            runtime.Instance.deinit(entry);
        }
        self.queued_entries.deinit(allocator);

        // Free thresholds
        self.thresholds.deinit(allocator);

        if (self.margins) |pair| allocator.destroy(pair);
        self.margins = null;
    }

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): the queued entries are unwrapped - reached only
    /// through the observer - so their targets are traced from here, each
    /// entry through its own VTable (no impl reaches another). Blink's
    /// IntersectionObserver::Trace reaches its observations_, whose
    /// IntersectionObservation::Trace visits the queued entries_
    /// (core/intersection_observer/intersection_observation.cc, Chromium
    /// 131.0.6778.0). In the collector's atomic pause; reads only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Registry.get(instance) orelse return;
        // The callback (refcount step 8).
        if (self.callback) |callback| engine.traceHeld(tracer, callback.hold);
        for (self.queued_entries.items) |entry| traceEntry(entry, tracer);
        for (self.delivering) |entry| traceEntry(entry, tracer);
    }

    fn traceEntry(entry: *runtime.Instance, tracer: *engine.Tracer) void {
        const trace = entry.vtable.trace_held_nodes orelse return;
        trace(entry, tracer);
    }
};

const Registry = runtime.OwnState(State, InternalState);

/// A live observer's: made in init, there until deinit.
fn getInternal(instance: *runtime.Instance) *InternalState {
    return Registry.get(instance).?;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // A node torn down stops being observed (dom.intersection_targets).
    @import("dom").intersection_targets.install(.{ .target_destroyed = &targetDestroyed, .observes = &observesTarget });
    // HTML "update the rendering" step 19: "For each doc of docs, run the
    // update intersection observations steps for doc, passing in the
    // relative high resolution time given now and doc's relevant global
    // object as the timestamp" - Intersection Observer's, which owns the
    // observers' state.
    @import("dom").update_the_rendering.installStep(.intersection_observations, &updateIntersectionObservationsStep);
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
    leaveObserving(instance);
    if (Registry.get(instance)) |internal| {
        if (internal.has_thresholds_array) engine.forgetTracedChild(instance, thresholds_slot);
        internal.has_thresholds_array = false;
        internal.deinit(runtime.allocatorOf(instance));
        Registry.remove(instance);
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// new IntersectionObserver(callback, options): "initialize a new
/// IntersectionObserver" (3.2.1).
///
/// Spec: https://w3c.github.io/IntersectionObserver/#initialize-a-new-intersectionobserver
///
/// `options` is converted by the binding before these steps: `root` is the
/// (Element or Document)? union and `threshold` the (double or
/// sequence<double>) one - a `double` that is NaN or infinite, and a root
/// that is neither, threw a TypeError there. What Chrome 157, Firefox 159
/// and Safari 27 do with each step is in
/// tmp/probes/bind1-nullmember/report-g3.txt (2026-11-24): a bad margin's
/// SyntaxError comes before a bad threshold's RangeError, thresholds come
/// back sorted, and `root` reads back the object given.
pub fn call_constructor(instance: *runtime.Instance, callback: callbacks.IntersectionObserverCallback, options: webidl.Opt(dictionaries.IntersectionObserverInit)) !void {
    const opts = if (options.was_passed) options.value else dictionaries.IntersectionObserverInit{};

    // 3. "Attempt to parse a margin from options.rootMargin. If a list is
    //    returned, set this's internal [[rootMargin]] slot to that.
    //    Otherwise, throw a SyntaxError exception." (default "0px")
    //    An absent member is its default, "0px", which parses to
    //    margin.zero (src/dom/intersection_margin.zig pins it): no parse.
    const root_margin = if (opts.rootMargin) |text| margin.parse(text.asSlice()) orelse return error.SyntaxError else margin.zero;
    // 4. The same from options.scrollMargin, into [[scrollMargin]].
    const scroll_margin = if (opts.scrollMargin) |text| margin.parse(text.asSlice()) orelse return error.SyntaxError else margin.zero;

    // 5. "Let thresholds be a list equal to options.threshold." (default 0)
    var single: [1]f64 = .{0};
    const given: []const f64 = if (opts.threshold) |threshold| switch (threshold) {
        .double => |value| one: {
            single[0] = value;
            break :one &single;
        },
        // The binding's sequence, borrowed for the call; copied below.
        .double_sequence => |many| many,
    } else &single;
    // 6. "If any value in thresholds is less than 0.0 or greater than 1.0,
    //    throw a RangeError exception."
    for (given) |value| if (value < 0.0 or value > 1.0) return error.RangeError;

    const internal = getInternal(instance);
    const allocator = runtime.allocatorOf(instance);

    // 2. "Set this's internal [[callback]] slot to callback": the binding
    //    hands the converted function over, and the observer keeps it
    //    (OWNED) with its callback context - a traced hold (refcount step
    //    8): the observer's holder anchor keeps it once the binding wraps
    //    `this`; until then the call's argument does.
    internal.callback = callback.keepTraced();

    // 7. "Sort thresholds in ascending order." Equal doubles are the same
    //    value, so an unstable sort gives the same list.
    try internal.thresholds.appendSlice(allocator, given);
    sorting.unstable(f64, internal.thresholds.items(), {}, std.sort.asc(f64));
    // 8. "If thresholds is empty, append 0 to thresholds."
    if (internal.thresholds.len == 0) try internal.thresholds.append(allocator, 0.0);
    // 9. "The thresholds attribute getter will return this sorted
    //    thresholds list."

    // 10. "Let delay be the value of options.delay."
    var delay = opts.delay orelse 0;
    // 11. "If options.trackVisibility is true and delay is less than 100,
    //     set delay to 100."
    internal.track_visibility = opts.trackVisibility orelse false;
    if (internal.track_visibility and delay < 100) delay = 100;
    // 12-13. [[delay]] and [[trackVisibility]].
    internal.delay = delay;
    const state = instance.getState(State);
    state.own.delay = delay;
    state.own.trackVisibility = internal.track_visibility;
    state.own.rootMargin = runtime.DOMString.initEmpty();
    state.own.scrollMargin = runtime.DOMString.initEmpty();

    // The root attribute: "the root provided to the IntersectionObserver
    // constructor, or null if none was provided" (2.2).
    if (opts.root) |root| switch (root) {
        inline else => |node| {
            const link = same_object.Link.to(node);
            internal.root = link.instance;
            internal.root_generation = link.generation;
        },
    };

    // Steps 3-4's [[rootMargin]] and [[scrollMargin]]: a block only for a
    // margin other than "0px" (InternalState.margins). The last step that
    // can fail; if a later one could, the errdefer's deinit frees it.
    if (!std.meta.eql(root_margin, margin.zero) or !std.meta.eql(scroll_margin, margin.zero)) {
        const pair = try allocator.create(InternalState.MarginPair);
        pair.* = .{ .root = root_margin, .scroll = scroll_margin };
        internal.margins = pair;
    }
}

/// The observer's root while it is alive; null for an implicit root
/// observer and once the root was collected (`InternalState.root`).
fn rootOf(internal: *const InternalState) ?*runtime.Instance {
    const root = internal.root orelse return null;
    return if (dom.refcount.weakLinkLive(root, internal.root_generation)) root else null;
}

/// Getter for root: the root the constructor was given; null when none was,
/// and once that root was collected (a weak link: `InternalState.root`).
pub fn get_root(instance: *runtime.Instance) anyerror!?typedefs.ElementOrDocument {
    const root = rootOf(getInternal(instance)) orelse return null;
    return dom.union_values.ofInstance(typedefs.ElementOrDocument, root);
}

/// Getter for rootMargin: [[rootMargin]] serialized (2.2) - "not guaranteed
/// to be identical to the options.rootMargin passed to the constructor".
pub fn get_rootMargin(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const text = try margin.serialize(instance.ctx.allocator, getInternal(instance).rootMargin());
    return runtime.DOMString.initOwned(text);
}

/// Getter for scrollMargin: [[scrollMargin]] serialized, likewise.
pub fn get_scrollMargin(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const text = try margin.serialize(instance.ctx.allocator, getInternal(instance).scrollMargin());
    return runtime.DOMString.initOwned(text);
}

/// Getter for thresholds: "return this's internal [[thresholds]] slot" as a
/// FrozenArray<double>. The slot never changes after construction, so the
/// array is made once, in the observer's relevant realm, and every read
/// returns it.
pub fn get_thresholds(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance);
    // The observer keeps its array; the binding gets a hold of its own.
    if (internal.has_thresholds_array) {
        if (engine.tracedValue(instance, thresholds_slot)) |array| return array.take();
    }
    const allocator = runtime.allocatorOf(instance);
    const values = try allocator.alloc(runtime.JSValue, internal.thresholds.len);
    defer allocator.free(values);
    for (internal.thresholds.constItems(), values) |threshold, *value| value.* = runtime.JSValue.fromNumber(threshold);
    const array = try engine.createFrozenArray(instance.ctx, values);
    errdefer array.release();
    try engine.traceValueChecked(instance, array.value, thresholds_slot);
    internal.has_thresholds_array = true;
    return array.take();
}

/// Where the observer keeps its `thresholds` array (Blink keeps the
/// thresholds as data and makes the array per read; Crane keeps one array so
/// that every read returns the same object).
const thresholds_slot: engine.TracedSlot = .{ .name = "thresholds" };

/// Getter for delay
pub fn get_delay(instance: *runtime.Instance) anyerror!i32 {
    const internal = getInternal(instance);
    return internal.delay;
}

/// Getter for trackVisibility
pub fn get_trackVisibility(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance);
    return internal.track_visibility;
}

/// Operation: observe
/// Starts observing the specified target element
///
/// Spec: https://w3c.github.io/IntersectionObserver/#dom-intersectionobserver-observe
pub fn call_observe(instance: *runtime.Instance, target: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);
    forgetCollectedTargets(instance, internal);

    // "Observe a target Element":
    // 1. If target is in observer's internal [[ObservationTargets]] slot,
    //    return.
    for (internal.observations.items()) |obs| {
        if (obs.target.instance == target) return;
    }

    // 2-4. A registration with previousThresholdIndex -1 and
    //    previousIsIntersecting false, and target added to
    //    [[ObservationTargets]]. (The registration's state lives here, with
    //    the target, not on the element.)
    try internal.observations.append(runtime.allocatorOf(instance), .{
        .target = same_object.Link.to(target),
        .previous_threshold_index = -1,
        .previous_is_intersecting = false,
    });
    @import("dom").intersection_targets.noteObserved(target);
    // An observer that could not be kept observes nothing (lane traceerr1):
    // its registrations would outlive its wrapper's collection.
    keepWhileObserving(instance, internal) catch |err| {
        endObservation(internal, internal.observations.len - 1);
        holdWhileObserving(instance, internal);
        return err;
    };

    // The new registration is processed by the next "run the update
    // intersection observations steps" (HTML "update the rendering" step
    // 19), which also delivers the observer's first notification - from a
    // task, after that update's Resize Observer step (16) has run its
    // callbacks. Crane renders on demand: the document whose step processes
    // this observer asks for that rendering opportunity, as Blink's
    // IntersectionObserver::observe schedules an animation frame
    // (core/intersection_observer/intersection_observer.cc).
    if (observingDocument(instance, internal)) |document| @import("dom").update_the_rendering.requestFrame(document);
}

/// Operation: unobserve
/// Stops observing the specified target element
///
/// Spec: https://w3c.github.io/IntersectionObserver/#dom-intersectionobserver-unobserve
pub fn call_unobserve(instance: *runtime.Instance, target: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);
    forgetCollectedTargets(instance, internal);

    // 1. Remove the registration whose observer is this from target, if
    //    present.
    // 2. Remove target from this's internal [[ObservationTargets]] slot, if
    //    present.
    for (internal.observations.items(), 0..) |obs, i| {
        if (obs.target.instance == target) {
            endObservation(internal, i);
            break;
        }
    }
    holdWhileObserving(instance, internal);
}

/// The registration at `i` ends, and its target hears that it does.
fn endObservation(internal: *InternalState, i: usize) void {
    @import("dom").intersection_targets.noteUnobserved(internal.observations.orderedRemove(i).target);
}

/// Operation: disconnect
/// Stops observing all target elements
///
/// Spec: https://w3c.github.io/IntersectionObserver/#dom-intersectionobserver-disconnect
pub fn call_disconnect(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);

    // For each target in this's [[ObservationTargets]]: 1. remove the
    // registration from target; 2. remove target from [[ObservationTargets]].
    for (internal.observations.items()) |obs| @import("dom").intersection_targets.noteUnobserved(obs.target);
    internal.observations.len = 0;

    // Clear queued entries
    for (internal.queued_entries.items) |entry| {
        runtime.Instance.deinit(entry);
    }
    internal.queued_entries.clearAndFree(runtime.allocatorOf(instance));
    holdWhileObserving(instance, internal);
}

// The same as direct members (codegen/direct_members.zig), of an element. One that fails has left what it found, and the
// generic call says why; entries that wait for the page are the generic disconnect()'s to free.

pub fn direct_observe(observer: @import("dom").ToWrite(State), target: *@import("dom").NodeBase) error{AskGeneric}!void {
    if (target.node_type != @import("dom").NodeBase.ELEMENT_NODE) return error.AskGeneric;
    call_observe(observer.instance, target.instance()) catch return error.AskGeneric;
}

pub fn direct_unobserve(observer: @import("dom").ToWrite(State), target: *@import("dom").NodeBase) error{AskGeneric}!void {
    if (target.node_type != @import("dom").NodeBase.ELEMENT_NODE) return error.AskGeneric;
    call_unobserve(observer.instance, target.instance()) catch return error.AskGeneric;
}

pub fn direct_disconnect(observer: @import("dom").ToWrite(State)) error{AskGeneric}!void {
    if (getInternal(observer.instance).queued_entries.items.len != 0) return error.AskGeneric;
    call_disconnect(observer.instance) catch return error.AskGeneric;
}

/// Operation: takeRecords
/// Returns the list of queued IntersectionObserverEntry objects and clears the queue
///
/// Spec: https://w3c.github.io/IntersectionObserver/#dom-intersectionobserver-takerecords
pub fn call_takeRecords(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance);

    // 1. Let queue be a copy of this's internal [[QueuedEntries]] slot.
    // 2. Clear this's internal [[QueuedEntries]] slot.
    const allocator = runtime.allocatorOf(instance);
    const entries = try internal.queued_entries.toOwnedSlice(allocator);
    defer allocator.free(entries);
    // No entries wait now: an observer that observes nothing leaves the list.
    listWhileActive(instance, internal);

    // 3. Return queue - a sequence<IntersectionObserverEntry>, an Array of
    // the current realm. Wrapping hands each entry to the wrapper cache,
    // which owns them from here; until the sequence holds them they are
    // traced from the observer (the redesign's P6).
    internal.delivering = entries;
    const made = engine.createSequenceOfPlatformObjects(engine.currentRealm() orelse instance.ctx, entries);
    internal.delivering = &.{};
    const array = made catch |err| {
        // Only the entries it had not wrapped: wrapping goes entry by entry,
        // and one wrapped before the failure is its wrapper cache's (freed
        // here too, it was freed twice - MutationObserver's takeRecords
        // frees its records the same way). No script ran since the wraps.
        for (entries) |entry| if (!engine.hasWrapper(entry)) runtime.Instance.deinit(entry);
        return err;
    };
    // OWNED: the binding takes it.
    return array.take();
}

// ============================================================================
// Internal methods
// ============================================================================

/// The observer's lifetime: "An IntersectionObserver will remain alive until
/// both of these conditions hold: there are no scripting references to the
/// observer, and the observer is not observing any targets." A target keeps
/// its observer alive through its registration in the spec; here the
/// observer holds its own wrapper while it observes anything - pending
/// activity, as Blink's IntersectionObserver is ActiveScriptWrappable while it
/// has observations - and lets it go when it observes nothing.
///
/// `keepWhileObserving` takes the hold when observing begins (observe), and
/// fails - taking none - when the engine could not record it (lane
/// traceerr1); `holdWhileObserving` lets it go when the observer observes
/// nothing, after any step that only removed observations - and with it the
/// observations' storage, which would otherwise wait for a collection with
/// every observer a page disconnected and dropped (node650, GitHub #650:
/// ResizeObserver's `holdWhileObserving` says how much). No script runs while
/// the update steps walk the list, and what waits in [[QueuedEntries]] stays
/// until it is delivered or taken.
fn keepWhileObserving(instance: *runtime.Instance, internal: *InternalState) engine.Error!void {
    if (internal.observations.len > 0 and !internal.kept_alive) {
        try engine.keepPlatformObjectAliveChecked(instance);
        internal.kept_alive = true;
    }
    holdWhileObserving(instance, internal);
}

fn holdWhileObserving(instance: *runtime.Instance, internal: *InternalState) void {
    if (internal.observations.len == 0) {
        if (internal.kept_alive) engine.releasePlatformObject(instance);
        internal.kept_alive = false;
        internal.observations.clearAndFree(runtime.allocatorOf(instance));
    }
    listWhileActive(instance, internal);
}

/// The Browser's list (`joinObserving`) holds every observer the update and
/// notify steps can reach: one that observes something, and one whose
/// [[QueuedEntries]] still wait for "notify intersection observers" (its
/// root is still in the DOM tree of its document, so step 2 lists it, though
/// it observes nothing now). Membership is not the keep: an observer that
/// observes nothing may be collected, entries and all.
fn listWhileActive(instance: *runtime.Instance, internal: *InternalState) void {
    if (internal.observations.len > 0 or internal.queued_entries.items.len > 0) joinObserving(instance) else leaveObserving(instance);
}

/// The observers that observe something are their Browser's list
/// (dom.browser_object_lists `.intersection_observers`) - what
/// dom.intersection_targets asks when a node is torn down. Found from the
/// observer's and the node's address: one Browser's, whatever realm each is
/// in. It was one list per thread, every Browser's observers in it.
fn joinObserving(instance: *runtime.Instance) void {
    const observing = browser_object_lists.of(instance, .intersection_observers) catch return;
    observing.add(instance) catch {};
}

fn leaveObserving(instance: *runtime.Instance) void {
    const observing = browser_object_lists.existing(instance, .intersection_observers) orelse return;
    observing.remove(instance);
}

/// dom.intersection_targets: `node` is being torn down - it is observed by
/// nothing from now on, and an observer whose last target it was lets its
/// hold go.
fn targetDestroyed(node: *runtime.Instance) void {
    const observing = browser_object_lists.existing(node, .intersection_observers) orelse return;
    var i: usize = 0;
    while (i < observing.slice().len) {
        const observer = observing.slice()[i];
        const internal = getInternal(observer);
        var j: usize = 0;
        var forgot = false;
        while (j < internal.observations.len) {
            if (internal.observations.items()[j].target.instance == node) {
                _ = internal.observations.orderedRemove(j);
                forgot = true;
            } else j += 1;
        }
        // holdWhileObserving may take the observer out of the list.
        const before = observing.slice().len;
        if (forgot) holdWhileObserving(observer, internal);
        if (observing.slice().len == before) i += 1;
    }
}

/// dom.intersection_targets: whether some observer observes `node`.
fn observesTarget(node: *runtime.Instance) bool {
    const observing = browser_object_lists.existing(node, .intersection_observers) orelse return false;
    for (observing.slice()) |observer| for (getInternal(observer).observations.items()) |observation| {
        if (observation.target.instance == node) return true;
    };
    return false;
}

/// Drop the observations of targets that have been collected: a collected
/// element is observed by nothing. A node torn down tells its observers
/// itself (dom.intersection_targets); this also catches a slot already
/// reissued when the observer next looks at its targets.
fn forgetCollectedTargets(instance: *runtime.Instance, internal: *InternalState) void {
    var i: usize = 0;
    var forgot = false;
    while (i < internal.observations.len) {
        if (internal.observations.items()[i].target.isLive()) {
            i += 1;
            continue;
        }
        _ = internal.observations.orderedRemove(i);
        forgot = true;
    }
    if (forgot) holdWhileObserving(instance, internal);
}

/// One observer, as a step or a task took it: callbacks run script, and may
/// drop the last reference to another observer (it disconnects, so its keep
/// goes) and a collection free it before its turn.
const Held = struct {
    observer: *runtime.Instance,
    generation: u64,

    /// The observer's state, if it is still the observer that was taken.
    fn live(self: Held) ?*InternalState {
        if (runtime.SlabAllocator.generationOf(self.observer) != self.generation) return null;
        return Registry.get(self.observer);
    }
};

/// The Document whose "run the update intersection observations steps"
/// processes the observer, and whose "notify intersection observers" calls
/// it: the one its root is in the DOM tree of. An explicit root's is the
/// root's node document (or the root, a Document); an implicit root
/// observer's root is "the top-level browsing context's document node"
/// (3.1, the implicit root) - step 1: "For the top-level browsing context,
/// this includes implicit root observers" - the active document of the
/// top-level traversable the observer's Window's document is in. Null for
/// an observer of a realm with no Window (nothing renders there).
fn observingDocument(observer: *runtime.Instance, internal: *const InternalState) ?*runtime.Instance {
    if (rootOf(internal)) |root| return (interfaces.Node.get_ownerDocument(root) catch null) orelse root;
    const record = observer.ctx.realm orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if (global.vtable != &interfaces.Window.vtable) return null;
    const document = (interfaces.Window.get_document(global) catch null) orelse return null;
    return @import("html").focus.topLevelDocumentOf(document);
}

/// "Run the update intersection observations steps" step 1 and "notify
/// intersection observers" step 2: the IntersectionObservers whose root is
/// in the DOM tree of `document` (`observingDocument`), from the Browser's
/// list (dom.browser_object_lists `.intersection_observers`, in the order
/// they joined it: `listWhileActive`). A snapshot: callbacks may add or
/// remove observers. OWNED by `allocator`.
fn observersOf(document: *runtime.Instance, allocator: std.mem.Allocator) ?[]Held {
    const observing = browser_object_lists.existing(document, .intersection_observers) orelse return null;
    var list: std.ArrayListUnmanaged(Held) = .empty;
    for (observing.slice()) |observer| {
        const internal = Registry.get(observer) orelse continue;
        if (observingDocument(observer, internal) != document) continue;
        list.append(allocator, .{ .observer = observer, .generation = runtime.SlabAllocator.generationOf(observer) }) catch {
            list.deinit(allocator);
            return null;
        };
    }
    return list.toOwnedSlice(allocator) catch {
        list.deinit(allocator);
        return null;
    };
}

/// HTML "update the rendering" step 19 for `document`: Intersection Observer
/// "run the update intersection observations steps" (3.2.10). The observers'
/// callbacks do not run here: "queue an IntersectionObserverEntry" step 3
/// queues a task to notify them (`queueIntersectionObserverTask`).
///
/// Spec: https://w3c.github.io/IntersectionObserver/#run-the-update-intersection-observations-steps
fn updateIntersectionObservationsStep(document: *runtime.Instance, frame: @import("dom").update_the_rendering.Frame) void {
    // The entries' time keeps computeIntersections' clock (not yet the
    // frame's relative high resolution time).
    _ = frame;
    const allocator = document.ctx.allocator;
    // 1. Let observer list be the IntersectionObservers whose root is in the
    //    DOM tree of document.
    const observers = observersOf(document, allocator) orelse return;
    defer allocator.free(observers);
    var queued = false;
    // 2. For each observer in observer list: for each target, compute its
    //    intersection and queue an IntersectionObserverEntry when its
    //    threshold index or intersecting state changed (computeIntersections).
    for (observers) |held| {
        const internal = held.live() orelse continue;
        forgetCollectedTargets(held.observer, internal);
        computeIntersections(held.observer, internal) catch |err| {
            // An observer whose update ran out of memory queues nothing this
            // time: a warning, as MutationObserver's notify logs its failed
            // invocations (lane leaks6), never an error report - nothing in
            // the program is wrong.
            log.warn("updating an intersection observer's observations failed: {s}", .{@errorName(err)});
            continue;
        };
        if (internal.queued_entries.items.len > 0) queued = true;
        listWhileActive(held.observer, internal);
    }
    // What a change has to be news to (html.layout_reads.boxesMoved). No
    // script ran in between: the callbacks are the task's.
    for (observers) |held| if (held.live()) |internal| @import("html").layout_reads.askedOf(internal.observations.items());
    // "Queue an IntersectionObserverEntry" step 3, once for the step's
    // entries: queue an intersection observer task for document.
    if (queued) queueIntersectionObserverTask(document);
}

/// A queued "notify intersection observers" task's document.
const NotifyTask = struct {
    allocator: std.mem.Allocator,
    document: *runtime.Instance,
    generation: u64,
};

/// Intersection Observer "queue an intersection observer task" (3.2.4) for
/// `document`.
///
/// Spec: https://w3c.github.io/IntersectionObserver/#queue-intersection-observer-task
fn queueIntersectionObserverTask(document: *runtime.Instance) void {
    const document_internals = @import("dom").document_internals;
    // 1. If document's IntersectionObserverTaskQueued flag is set to true,
    //    return.
    if (document_internals.intersectionObserverTaskQueued(document)) return;
    const loop = document.ctx.getOptionalEventLoop() orelse return;
    const allocator = document.ctx.allocator;
    // Out of memory, the task is not queued now and nothing is lost: the
    // entries stay in their observers' [[QueuedEntries]] and the flag stays
    // false, so the next update - asked for here - queues it (its step finds
    // the entries waiting). A rendering step has no caller to report to (HTML
    // "update the rendering" has no failure path; its steps return nothing),
    // and Crane's other steps drop an allocation failure the same way
    // (Document's reveal step, ResizeObserver's gather).
    const task = allocator.create(NotifyTask) catch return retryNextFrame(document);
    const generation = runtime.SlabAllocator.generationOf(document);
    task.* = .{ .allocator = allocator, .document = document, .generation = generation };
    // 2. Set document's IntersectionObserverTaskQueued flag to true.
    document_internals.setIntersectionObserverTaskQueued(document, true) catch {
        allocator.destroy(task);
        return retryNextFrame(document);
    };
    // 3. Queue a task on the IntersectionObserver task source associated
    //    with the document's event loop to notify intersection observers.
    //    The task's document is `document`: one that can never be fully
    //    active again drops it (`dropNotifyTask`).
    loop.queueTask(.{
        .callback = notifyIntersectionObservers,
        .context = task,
        .drop = dropNotifyTask,
        .document = document,
        .document_generation = generation,
        .source = .intersection_observer,
    });
}

/// The update that could not queue its task asks for the next rendering
/// opportunity, whose step queues it.
fn retryNextFrame(document: *runtime.Instance) void {
    @import("dom").update_the_rendering.requestFrame(document);
}

/// The task never runs (its loop ends, or its document can never be fully
/// active again): its context goes, and the flag with it, if the document
/// is still the one it was queued for.
fn dropNotifyTask(data: ?*anyopaque) void {
    const task: *NotifyTask = @ptrCast(@alignCast(data orelse return));
    if (runtime.SlabAllocator.generationOf(task.document) == task.generation) {
        @import("dom").document_internals.setIntersectionObserverTaskQueued(task.document, false) catch {};
    }
    task.allocator.destroy(task);
}

/// Intersection Observer "notify intersection observers" (3.2.5) for the
/// task's document.
///
/// Spec: https://w3c.github.io/IntersectionObserver/#notify-intersection-observers-algo
fn notifyIntersectionObservers(data: ?*anyopaque) void {
    const task: *NotifyTask = @ptrCast(@alignCast(data orelse return));
    const document = task.document;
    const generation = task.generation;
    task.allocator.destroy(task);
    if (runtime.SlabAllocator.generationOf(document) != generation) return;
    // 1. Set document's IntersectionObserverTaskQueued flag to false.
    @import("dom").document_internals.setIntersectionObserverTaskQueued(document, false) catch {};
    // 2. Let notify list be a list of all IntersectionObservers whose root
    //    is in the DOM tree of document.
    const allocator = document.ctx.allocator;
    const observers = observersOf(document, allocator) orelse return;
    defer allocator.free(observers);
    // 3. For each observer in notify list: 3.1-3.5 (invokeCallback). A
    //    callback may end another observer, which `live` sees.
    for (observers) |held| {
        const internal = held.live() orelse continue;
        invokeCallback(held.observer, internal) catch |err| {
            // The host's abort ended the callback (a navigation away,
            // Runtime.terminateExecution, the Browser's stop): no failure
            // (engine.Error.ScriptAborted; GitHub #612).
            if (err == error.ScriptAborted) {
                log.debug("an intersection observer's callback was aborted", .{});
            } else {
                log.warn("invoking an intersection observer's callback failed: {s}", .{@errorName(err)});
            }
        };
        // Its entries delivered, an observer that observes nothing leaves
        // the list (`listWhileActive`).
        if (held.live()) |after| listWhileActive(held.observer, after);
    }
}

/// Compute intersections for all observed targets
fn computeIntersections(observer: *runtime.Instance, internal: *InternalState) !void {
    std.log.debug("[IntersectionObserver] computeIntersections: {} observations", .{internal.observations.len});
    const realm = observer.ctx;
    const time: typedefs.DOMHighResTimeStamp = @as(f64, @floatFromInt(clock.monotonicMillis()));

    for (internal.observations.items(), 0..) |*obs, idx| {
        std.log.debug("[IntersectionObserver] Processing observation {}", .{idx});
        // A target collected since the observer last looked: not observed.
        if (!obs.target.isLive()) continue;
        const target = obs.target.instance;

        // Steps 5-6: a target the explicit root cannot see skips to step 11
        // with step 4's zero targetRect and intersectionRect.
        const skipped = skipsToStep11(internal, target);

        // Step 7: targetRect, "the DOMRectReadOnly obtained by getting the
        // bounding box for target" - CSSOM View's steps 2-4
        // (dom.client_rects.boundingRect) over the renderer's client rects for
        // it (html.layout_reads, the read Element.getBoundingClientRect
        // takes) - or step 4's zero rect for a skipped target. What is in a
        // drawing has its stroke in the box as well, which getBoundingClientRect
        // leaves out: a line of a chart is all stroke, and would be seen at
        // the place of a box of no height. So in all three browsers (Blink
        // InitializeTargetRect, WebKit localBoundsForIntersection; Gecko's
        // getBoundingClientRect has the stroke itself; WPT
        // intersection-observer/svg-stroke-change.html; docs/deviations.md).
        const rects_allocator = realm.allocator;
        const rects: []const @import("platform").Rect = if (skipped or !@import("html").layout_reads.isShown(target)) &.{} else try @import("html").layout_reads.seenRects(target, rects_allocator);
        defer rects_allocator.free(rects);
        // A target with NO BOX - display:none on it or an ancestor,
        // display:contents, disconnected - intersects nothing: its one entry
        // has isIntersecting false, intersectionRatio 0, and a zero
        // boundingClientRect, intersectionRect and rootBounds. Golden rule 2,
        // no newer spec, all three browsers aligned: read literally, step 11
        // makes step 7's zero rect at the origin edge-adjacent to rootBounds,
        // so intersecting at ratio 1, but Chrome 157, Firefox 161 and Safari
        // 27.0 all answer as above (probed 2026-12-10, Crane test
        // crane/survey1-320-io-no-box.html; WPT intersection-observer/
        // display-none.html and display-contents.html expect the same).
        // Blink IntersectionGeometry treats a target with no LayoutObject as
        // invalid geometry, Gecko DOMIntersectionObserver::Update returns
        // with no frame before computing rootBounds, WebKit's
        // computeIntersectionState never computes without a renderer.
        // [ruling survey1-18], GitHub #320.
        //
        // With a renderer, the box is its answer: a target has one when the
        // renderer gives it client rects. With none (every platform Crane
        // builds today), "being rendered" stands in for having a box - HTML's
        // layout-less answer, dom.style.engine.isBeingRendered (ruling Q4) -
        // and a rendered target keeps the stand-in geometry below (a zero
        // rect at the origin, intersecting the stand-in root): the user's
        // lazy-loading ruling applied to script, so lazy loaders, infinite
        // scroll and visibility-gated features keep working without a
        // renderer ([ruling survey1-23]; the lazy load observer's "rendered
        // means load", lane ifr1, [ruling survey1-21]).
        const has_box = if (@import("platform").capabilities.layout == .unsupported)
            dom.style.engine.isBeingRendered(target) catch false
        else
            rects.len != 0;
        const no_box = !skipped and !has_box;
        const box = dom.client_rects.boundingRect(rects);
        const target_x = box.x;
        const target_y = box.y;
        const target_width = box.width;
        const target_height = box.height;
        const target_area = target_width * target_height;

        std.log.debug("[IntersectionObserver] Target rect: x={d}, y={d}, w={d}, h={d}, area={d}", .{ target_x, target_y, target_width, target_height, target_area });

        // The root intersection rectangle (IntersectionObserver 2.2, "root
        // intersection rectangle"), in viewport coordinates [ruling
        // lazy635-16]:
        // 1. An implicit root observer: "treated as if the root were the
        //    top-level browsing context's document" - its viewport. Crane
        //    does not compose a child document's boxes into its ancestors'
        //    (the lazy load observer's stated approximation,
        //    docs/deviations.md): the root is the target's own document's
        //    viewport, which for an iframe's document is the iframe's content
        //    box (Window innerWidth/innerHeight, [ruling lazy635-11]).
        // 2. A Document root: "the size of the document's viewport".
        // 3. An Element root with a content clip: its padding area.
        // 4. Otherwise: the bounding box of the intersection root.
        // [[rootMargin]] is not applied yet (the TODO below).
        // TODO(renderer): [[rootMargin]] is parsed, validated and serialized
        // (`rootMargin`), and not applied: until lane bind1 it was never
        // parsed, so the rectangle never had one, and applying one moves
        // results (intersection-observer/root-margin-rounding.html). When it
        // is applied: Chrome 157, Firefox 159 and Safari 27 all resolve a top
        // or bottom percentage against the root's HEIGHT and a left or right
        // one against its WIDTH (probe tmp/probes/bind1-nullmember/
        // report-g3.txt, 2026-11-24), where the spec's text says the width
        // for all four.
        const root_rect = rootRectangle(internal, target, rects_allocator) catch Rect{};
        const root_x: f64 = root_rect.x;
        const root_y: f64 = root_rect.y;
        const root_width: f64 = root_rect.width;
        const root_height: f64 = root_rect.height;

        // "Compute the intersection" steps 2-3: what the boxes around the
        // target, up to the root, show of it; then step 5, the root's.
        const shown = shownAround(target, internal, .{ .x = target_x, .y = target_y, .width = target_width, .height = target_height });
        const intersect_left = @max(shown.left, root_x);
        const intersect_top = @max(shown.top, root_y);
        const intersect_right = @min(shown.right, root_x + root_width);
        const intersect_bottom = @min(shown.bottom, root_y + root_height);

        var intersect_width: f64 = 0;
        var intersect_height: f64 = 0;
        var is_intersecting = false;

        if (no_box) {
            // No box: not intersecting (`no_box`).
        } else if (skipped) {
            // Step 11 after a skip: not intersecting. The step's text
            // compares step 4's zero targetRect with rootBounds, which can
            // touch at the origin; all three browsers report a skipped target
            // as not intersecting whatever the rects - Blink
            // IntersectionGeometry::RootAndTarget / ComputeRelationship
            // (intersection_geometry.cc @354c2ed714: kInvalid returns before
            // any geometry), Gecko DOMIntersectionObserver::Intersect
            // (dom/base/DOMIntersectionObserver.cpp: `return {isSimilarOrigin}`
            // with no intersection rect, so Intersects() is false), WebKit
            // IntersectionObserver::computeIntersectionState
            // (canComputeIntersection stays false). Golden rule 2, all three
            // aligned, no newer spec: user ruling 2026-11-28 (lane io2).
        } else if (intersect_right >= intersect_left and intersect_bottom >= intersect_top and shown.right >= shown.left and shown.bottom >= shown.top) {
            // 11. "Let isIntersecting be true if targetRect and rootBounds
            // intersect or are edge-adjacent, even if the intersection has
            // zero area (because rootBounds or targetRect have zero area)":
            // the intersection rectangle, empty for an edge-adjacent target
            // (whose intersectionArea, step 10, is then 0) - and a zero-area
            // target inside the root's bounds.
            intersect_width = intersect_right - intersect_left;
            intersect_height = intersect_bottom - intersect_top;
            is_intersecting = true;
        }

        std.log.debug("[IntersectionObserver] is_intersecting={}, intersection_rect=({d},{d},{d},{d})", .{ is_intersecting, intersect_left, intersect_top, intersect_width, intersect_height });

        // Calculate intersection ratio
        var intersection_ratio: f64 = 0;
        if (target_area > 0 and is_intersecting) {
            const intersect_area = intersect_width * intersect_height;
            intersection_ratio = @min(intersect_area / target_area, 1.0);
        } else if (target_area == 0 and is_intersecting) {
            // Per spec: if target area is 0 but intersecting, ratio is 1
            intersection_ratio = 1.0;
        }

        std.log.debug("[IntersectionObserver] intersection_ratio={d}", .{intersection_ratio});

        // Find threshold index
        var threshold_index: i32 = 0;
        for (internal.thresholds.constItems()) |threshold| {
            if (intersection_ratio >= threshold) {
                threshold_index += 1;
            } else {
                break;
            }
        }

        // Check if we need to queue an entry (threshold crossing or intersection state change)
        const should_queue = (threshold_index != obs.previous_threshold_index) or
            (is_intersecting != obs.previous_is_intersecting);

        if (should_queue) {
            // The rects are objects from here on: an update that changes
            // nothing for a target, as most of a page's targets most of the
            // time, makes none.
            const bounding_rect = try interfaces.DOMRectReadOnly.call_constructor(realm, webidl.Opt(f64).passed(box.x), webidl.Opt(f64).passed(box.y), webidl.Opt(f64).passed(box.width), webidl.Opt(f64).passed(box.height));
            // The entry made below takes them (nothing else ever names them).
            const bounding_generation = runtime.SlabAllocator.generationOf(bounding_rect);
            var rects_taken = false;
            defer if (!rects_taken) bounding_rect.releaseIfUnwrapped(bounding_generation);
            // A target with no box reports a zero rootBounds (`no_box`).
            const root_bounds = try interfaces.DOMRectReadOnly.call_constructor(
                realm,
                webidl.Opt(f64).passed(if (no_box) 0 else root_x),
                webidl.Opt(f64).passed(if (no_box) 0 else root_y),
                webidl.Opt(f64).passed(if (no_box) 0 else root_width),
                webidl.Opt(f64).passed(if (no_box) 0 else root_height),
            );
            const root_generation = runtime.SlabAllocator.generationOf(root_bounds);
            defer if (!rects_taken) root_bounds.releaseIfUnwrapped(root_generation);

            // Create intersection rect
            const intersection_rect = try interfaces.DOMRectReadOnly.call_constructor(
                realm,
                webidl.Opt(f64).passed(if (is_intersecting) intersect_left else 0),
                webidl.Opt(f64).passed(if (is_intersecting) intersect_top else 0),
                webidl.Opt(f64).passed(intersect_width),
                webidl.Opt(f64).passed(intersect_height),
            );
            const intersection_generation = runtime.SlabAllocator.generationOf(intersection_rect);
            defer if (!rects_taken) intersection_rect.releaseIfUnwrapped(intersection_generation);

            // Create the entry: it takes the three rects and holds the target.
            const entry = try interfaces.IntersectionObserverEntry.initWith(realm.allocator, realm, .{
                .time = time,
                .root_bounds = @as(?*runtime.Instance, root_bounds),
                .bounding_client_rect = bounding_rect,
                .intersection_rect = intersection_rect,
                .is_intersecting = is_intersecting,
                .is_visible = false, // isVisible (would need visibility computation)
                .intersection_ratio = intersection_ratio,
                .target = target,
            });
            rects_taken = true;

            // Queue the entry
            internal.queued_entries.append(runtime.allocatorOf(observer), entry) catch |err| {
                runtime.Instance.deinit(entry);
                return err;
            };

            // Update previous state
            obs.previous_threshold_index = threshold_index;
            obs.previous_is_intersecting = is_intersecting;
        }
    }
}

const Rect = @import("platform").Rect;

/// The edges of what is left of a rectangle that boxes clip: one past the other
/// where nothing is.
const Shown = struct { left: f64, top: f64, right: f64, bottom: f64 };

/// "Compute the intersection" step 3: `rect`, `target`'s, clipped to each box
/// before the root in its containing block chain that clips what is in it, a
/// scroll container's moved out by [[scrollMargin]] ("apply scroll margin to a
/// scrollport": its percentages are of the scrollport). The page alone: Crane
/// composes no document's boxes into the one around it (`computeIntersections`).
fn shownAround(target: *runtime.Instance, internal: *const InternalState, rect: Rect) Shown {
    var out: Shown = .{ .left = rect.x, .top = rect.y, .right = rect.x + rect.width, .bottom = rect.y + rect.height };
    const layout_reads = @import("html").layout_reads;
    const root = rootOf(internal);
    const within = if (root) |r| (if ((interfaces.Node.get_nodeType(r) catch 0) == 9) null else r) else null;
    var at = target;
    while (layout_reads.clipAround(at, within)) |clip| : (at = clip.element) {
        const out_by: [4]f64 = if (clip.scroll_container) margin.resolve(internal.scrollMargin(), clip.right - clip.left, clip.bottom - clip.top) else @splat(0);
        out.top = @max(out.top, clip.top - out_by[0]);
        out.right = @min(out.right, clip.right + out_by[1]);
        out.bottom = @min(out.bottom, clip.bottom + out_by[2]);
        out.left = @max(out.left, clip.left - out_by[3]);
    }
    return out;
}

/// The root intersection rectangle for `target` (the numbered comment at its
/// use in `computeIntersections`), in viewport coordinates: a document's
/// viewport, or an Element root's padding area (content clip) or bounding
/// box, read from the renderer (html.layout_reads).
fn rootRectangle(internal: *const InternalState, target: *runtime.Instance, allocator: std.mem.Allocator) !Rect {
    const root = rootOf(internal) orelse {
        // 1. The implicit root: the target's document's viewport.
        const document = (interfaces.Node.get_ownerDocument(target) catch null) orelse return .{};
        return viewportOf(document);
    };
    // 2. A Document root: its viewport.
    if ((interfaces.Node.get_nodeType(root) catch 0) == 9) return viewportOf(root);
    const rects = try @import("html").layout_reads.clientRects(root, allocator);
    defer allocator.free(rects);
    const box = dom.client_rects.boundingRect(rects);
    // 3. A content clip (overflow other than visible): the padding area -
    // the border box less its borders, the client box's offsets.
    if (@import("html").layout_reads.layoutBox(root)) |metrics| {
        if (metrics.flags.scroll_container) return .{ .x = box.x + metrics.client.x, .y = box.y + metrics.client.y, .width = metrics.client.width, .height = metrics.client.height };
    }
    // 4. Its bounding box.
    return .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
}

/// The viewport of `document` in its own coordinates: (0, 0) and its
/// Window's innerWidth x innerHeight; empty for a document with no Window.
fn viewportOf(document: *runtime.Instance) Rect {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return .{};
    const width = interfaces.Window.get_innerWidth(@ptrCast(@alignCast(window))) catch return .{};
    const height = interfaces.Window.get_innerHeight(@ptrCast(@alignCast(window))) catch return .{};
    return .{ .width = @floatFromInt(width), .height = @floatFromInt(height) };
}

/// "Run the update intersection observations steps" steps 5 and 6 for
/// `target`: whether it skips to step 11 - with an explicit root, a target
/// not in the root's document (step 5), or, with an Element root, one that
/// is not a descendant of the root in the containing block chain (step 6;
/// intersection-observer/explicit-root-different-document.html,
/// not-in-containing-block-chain.html). The implicit root takes neither.
///
/// Step 6's chain is read from computed style (dom.containing_block), and
/// so is whether target and root generate boxes. Crane lays nothing out:
/// with no renderer every box is absent (docs/platform-protocol.md 6.9,
/// D3), which would make every explicit-root target skip here, while the
/// in-chain targets below keep Crane's stand-in geometry. Box existence is
/// taken from style for this check only, and the stand-in geometry is left
/// as it was (main, 2026-11-28).
fn skipsToStep11(internal: *const InternalState, target: *runtime.Instance) bool {
    const root = rootOf(internal) orelse return false;
    const root_is_document = (interfaces.Node.get_nodeType(root) catch 0) == 9;
    const root_document = if (root_is_document) root else (interfaces.Node.get_ownerDocument(root) catch null);
    // Step 5: "target is not in the same document as the intersection
    // root" (Gecko compares OwnerDoc; Blink compares the documents' frames).
    const target_document = interfaces.Node.get_ownerDocument(target) catch null;
    if (target_document == null or target_document != root_document) return true;
    // Step 6, for an Element root only.
    if (root_is_document) return false;
    return !@import("dom").containing_block.isContainingBlockAncestor(target, root);
}

/// Notify intersection observers, step 3 for this observer.
///
/// Spec: https://w3c.github.io/IntersectionObserver/#notify-intersection-observers
fn invokeCallback(observer: *runtime.Instance, internal: *InternalState) !void {
    const realm = observer.ctx;
    const allocator = runtime.allocatorOf(observer);

    // 1. If observer's internal [[QueuedEntries]] slot is empty, continue.
    if (internal.queued_entries.items.len == 0) return;
    // 2. Let queue be a copy of observer's internal [[QueuedEntries]] slot.
    // 3. Clear observer's internal [[QueuedEntries]] slot.
    const queue = try internal.queued_entries.toOwnedSlice(allocator);
    defer allocator.free(queue);

    // 4. Let callback be the value of observer's internal [[callback]] slot.
    const traced = internal.callback orelse {
        for (queue) |entry| runtime.Instance.deinit(entry);
        return;
    };
    // A collected callback (no trace reached its observer) delivers nothing.
    if (traced.hold.isEmpty()) {
        for (queue) |entry| runtime.Instance.deinit(entry);
        return;
    }
    const callback = traced.asFunction();

    // The entries are handed to the generated invoker, which makes queue a
    // sequence<IntersectionObserverEntry> in the callback's realm and world
    // (WebIDL invoke steps 5 and 10) - each wrap hands an entry to its
    // wrapper cache. After the call, on every path, the entries nothing
    // wrapped are freed (dom.callback_sequences.HandedObjects): freeing all
    // of them when the sequence failed part-way freed the wrapped ones twice.
    var handed: dom.callback_sequences.HandedObjects = undefined;
    handed.init(allocator, queue) catch |err| {
        dom.callback_sequences.HandedObjects.freeAllUnhanded(queue);
        return err;
    };
    defer handed.end();
    // Traced from the observer while the invoker converts them (P6); cleared
    // before `handed.end()` frees what is left.
    internal.delivering = queue;
    defer internal.delivering = &.{};

    // 5. Invoke callback with queue as the first argument, observer as the
    // second argument, and observer as the callback this value. If this
    // throws an exception, report the exception.
    const returned = try callbacks.call.IntersectionObserverCallback.invoke(realm, &callback, .{ .value = .{ .instance = observer } }, .{
        .entries = queue,
        .observer = observer,
    }, .{ .report = .{ .report = reportException, .host = realm } }, allocator);
    switch (returned) {
        .normal => |held| held.release(allocator),
        .throw => |thrown| thrown.release(),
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
