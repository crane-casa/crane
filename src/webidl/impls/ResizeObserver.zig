//! Implementation for ResizeObserver interface
//!
//! Spec: https://drafts.csswg.org/resize-observer-1/
//!
//! The observer keeps its [[callback]], its [[observationTargets]] (each a
//! ResizeObservation: the target, the observed box, the last reported size)
//! and, between a gather and its broadcast, its [[activeTargets]] and whether
//! it skipped any. HTML "update the rendering" step 16.2.5-16.3 runs the
//! gather/broadcast loop for each document (dom.resize_observations, the
//! hook this type installs), after the step's style update.
//!
//! Sizes come from the platform's layout (`platform.contentBox`: the content box
//! and the border box's size). A platform that lays out nothing gives no box:
//! every size is 0x0, as for an element that has none (display: none), so an
//! observation is delivered once, when it starts (its last reported size
//! begins at -1 x -1).
//!
//! Lifetime (3.5): the observer lives while script references it or it
//! observes a target - it keeps its own wrapper while it observes anything
//! (engine.keepPlatformObjectAlive, as IntersectionObserver does) and is on
//! its Browser's list of observing ResizeObservers
//! (dom.browser_object_lists `.resize_observers`). Targets are weak links: a
//! collected element is observed by nothing.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const infra = @import("infra");
const platform = @import("platform");
const same_object = dom.same_object;
const browser_object_lists = dom.browser_object_lists;
const ResizeObserver = interfaces.ResizeObserver;
const Size = dom.resize_observations.Size;

pub const State = ResizeObserver.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
};

/// The box a ResizeObservation watches (ResizeObserverBoxOptions).
const Box = enums.ResizeObserverBoxOptions;

/// A ResizeObservation (3.1).
const Observation = struct {
    /// The target, weakly: a collected element is observed by nothing.
    target: same_object.Link,
    observed_box: Box,
    /// lastReportedSizes' one entry; (-1, -1) until the first broadcast.
    last_reported: Size = .{ .inline_size = -1, .block_size = -1 },
};

/// What an observer keeps allocated is in `runtime.allocatorOf` it.
///
/// Kept by value in the observer's own State (runtime.OwnState; node650,
/// GitHub #650): no block of its own, as Blink and WebKit keep these in the
/// ResizeObserver object itself.
pub const InternalState = struct {
    /// runtime.FlattenedState's `_embedded`: the observer's State holds it.
    pub const embedded_in_state = true;

    /// [[callback]], OWNED - released in deinit - a TRACED hold
    /// (engine.TracedHold; refcount step 8, decision D7): the observer's holder
    /// anchor keeps it (`traceHeldNodes`), so a callback that closes over its
    /// observer or its target pins neither past the observer's own lifetime.
    /// Strong on an engine with no traced values.
    callback: ?engine.TracedCallback = null,
    /// [[observationTargets]]. The first one is in place: an observer that
    /// observes one element, as most do, allocates nothing for it (node650,
    /// GitHub #650). No step keeps a pointer to an entry past a change of the
    /// list.
    observations: infra.FirstInPlaceList(Observation) = .{},
    /// [[activeTargets]]: the targets, looked up again at the broadcast
    /// (another observer's callback may unobserve one in between).
    active: std.ArrayListUnmanaged(same_object.Link) = .empty,
    /// [[skippedTargets]] is not empty.
    skipped: bool = false,
    /// The observer keeps its own wrapper while it observes anything.
    kept_alive: bool = false,
    /// The entries being wrapped for the callback: traced from here until
    /// the sequence holds them.
    delivering: []const *runtime.Instance = &.{},

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        if (self.callback) |callback| callback.release();
        self.callback = null;
        self.observations.deinit(allocator);
        self.active.deinit(allocator);
    }

    /// runtime.VTable.ends_plainly: it observes nothing, so it is not on its
    /// Browser's list (`holdWhileObserving`), and keeps no list of its own:
    /// `deinit` would find the hold of its callback and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "callback", "observations", "active", "skipped", "kept_alive", "delivering" });
        }
        const self: *const InternalState = &state._embedded;
        return !self.kept_alive and self.observations.len == 0 and self.observations.block_capacity == 0 and
            self.active.capacity == 0 and self.delivering.len == 0;
    }

    pub fn letGo(state: anytype) void {
        if (state._embedded.callback) |callback| callback.release();
        state._embedded.callback = null;
    }

    /// runtime.VTable.trace_held_nodes: trace the callback and entries being
    /// wrapped (each entry reaches its target through its own trace).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Registry.get(instance) orelse return;
        if (self.callback) |callback| engine.traceHeld(tracer, callback.hold);
        for (self.delivering) |entry| {
            const trace = entry.vtable.trace_held_nodes orelse continue;
            trace(entry, tracer);
        }
    }
};

const Registry = runtime.OwnState(State, InternalState);

/// A live observer's: made in init, there until deinit.
fn getInternal(instance: *runtime.Instance) *InternalState {
    return Registry.get(instance).?;
}

/// The hooks this type owns, installed once at process start.
pub fn installHooks() void {
    dom.resize_observations.install(.{ .run = runSteps });
    // A destroyed document's observers observe nothing more
    // (`endObservationsIn`). Document-only: ResizeObserver is a Window's, and
    // the Browser's list of observing ResizeObservers is the window thread's.
    dom.unloading_cleanup.installDocumentOnly(&endObservationsIn);
    // A node torn down stops being observed (dom.intersection_targets: the
    // observers' one list of target-destroyed steps; GitHub #174).
    dom.intersection_targets.install(.{ .target_destroyed = &targetDestroyed, .observes = &observesTarget });
}

/// dom.intersection_targets: `node` is being torn down - from Node.deinit,
/// before its storage is freed, so the address is still that node's - and
/// no resize observer observes it from now on: an observer whose last
/// target it was lets its keep go (3.5: alive while observing). WebKit's
/// Element::~Element() -> disconnectFromResizeObservers() ->
/// ResizeObserver::targetDestroyed -> removeObservation, which drops the
/// target's observation and its wait for a first observation
/// (Source/WebCore/page/ResizeObserver.cpp). Before, the observer noticed
/// only at its next observe() or gather (`forgetCollectedTargets`), and a
/// page that requests no frame runs no gather: it stayed kept for the
/// page's life (lane keepaudit1's gc_bench: +1 live per cycle). Nothing is
/// delivered and no script runs; targets are weak, so no node's lifetime
/// changes.
fn targetDestroyed(node: *runtime.Instance) void {
    // Nothing before an observer of this Browser has observed.
    const observing = browser_object_lists.existing(node, .resize_observers) orelse return;
    var i: usize = 0;
    while (i < observing.slice().len) {
        const observer = observing.slice()[i];
        const internal = getInternal(observer);
        var forgot = false;
        var j: usize = 0;
        while (j < internal.observations.len) {
            if (internal.observations.items()[j].target.instance == node) {
                _ = internal.observations.orderedRemove(j);
                forgot = true;
            } else j += 1;
        }
        // [[activeTargets]]: a gather's target not yet broadcast.
        j = 0;
        while (j < internal.active.items.len) {
            if (internal.active.items[j].instance == node) {
                _ = internal.active.orderedRemove(j);
            } else j += 1;
        }
        // holdWhileObserving may take the observer off the list.
        const before = observing.slice().len;
        if (forgot) holdWhileObserving(observer, internal);
        if (observing.slice().len == before) i += 1;
    }
}

/// dom.intersection_targets: whether some observer observes `node`.
fn observesTarget(node: *runtime.Instance) bool {
    const observing = browser_object_lists.existing(node, .resize_observers) orelse return false;
    for (observing.slice()) |observer| for (getInternal(observer).observations.items()) |observation| {
        if (observation.target.instance == node) return true;
    };
    return false;
}

/// An unloading document cleanup step: `realm`'s document is destroyed, and
/// each ResizeObserver of the realm observes nothing from now on - as its
/// disconnect() leaves it: no observation, no active target, its keep ended
/// and off the Browser's list. Only its own realm's document runs an
/// observer's gather and broadcast (`runSteps`), and a destroyed document
/// never runs them again, so its observations could only keep it: an observer
/// stayed kept (`keepWhileObserving`) until an observe() or a rendering step
/// forgot its targets, and a removed frame's observer lived for as long as
/// script held the frame's Window, whatever it observed - an element nothing
/// reaches, one of the held frame document, one of the live parent document
/// (lane keepaudit1, queue 245, [ruling keepaudit1-4]: +1 live per frame in
/// gc_bench). Nothing is observable: ResizeObserver has no takeRecords().
/// Targets are weak links, so no node's lifetime changes. Blink delivers
/// nothing to an observer of a destroyed context either: its
/// ActiveScriptWrappableManager keeps no wrapper of one
/// (ScriptWrappableIsActive), whatever ResizeObserver::HasPendingActivity
/// (core/resize_observer/resize_observer.cc: active observations) says.
fn endObservationsIn(realm: runtime.Context) void {
    const scope = realm.browserScope() orelse return;
    const observing = browser_object_lists.existingIn(scope, .resize_observers) orelse return;
    // Backwards: each observer that ends leaves the list (swapRemove moves
    // the last entry, already visited, into the vacated slot).
    var i = observing.slice().len;
    while (i > 0) {
        i -= 1;
        const observers = observing.slice();
        if (i >= observers.len) continue;
        const observer = observers[i];
        if (observer.ctx != realm) continue;
        observeNothing(observer, getInternal(observer));
    }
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
        internal.deinit(runtime.allocatorOf(instance));
        Registry.remove(instance);
    }
}

/// new ResizeObserver(callback): 1-3. The [[callback]] (the binding hands
/// the converted function over) and an empty [[observationTargets]]. 4. "Add
/// this to Document.[[resizeObservers]]": the observers a document runs are
/// those of its realm that observe something (`runSteps`), so an observer
/// joins its Browser's list when it starts observing.
pub fn call_constructor(instance: *runtime.Instance, callback: callbacks.ResizeObserverCallback) !void {
    getInternal(instance).callback = callback.keepTraced();
}

/// `new ResizeObserver(callback)`, answered from the call's own words
/// (engines/v8 direct_members.zig `tryConstruct`): what `call_constructor`
/// makes for it.
pub fn direct_constructor(realm: runtime.Context, callback: callbacks.ResizeObserverCallback) error{AskGeneric}!*runtime.Instance {
    const instance = ResizeObserver.init(realm.allocator, realm) catch return error.AskGeneric;
    getInternal(instance).callback = callback.keepTraced();
    return instance;
}

/// observe(target, options)
pub fn call_observe(instance: *runtime.Instance, target: *runtime.Instance, options: webidl.Opt(dictionaries.ResizeObserverOptions)) anyerror!void {
    const internal = getInternal(instance);
    forgetCollectedTargets(instance, internal);
    // 2. Let observedBox be options' box.
    const opts = if (options.was_passed) options.value else dictionaries.ResizeObserverOptions{};
    const observed_box: Box = opts.box orelse ._content_box_;
    // 1. If target is in [[observationTargets]], call unobserve() with it -
    //    the observation only: the new one takes its place at once, so what
    //    the observer holds while it observes stays. A departure where the
    //    box is the same (GitHub #1293, docs/deviations.md): that one goes on,
    //    with the size that it last reported. The new one would have none, and
    //    a page whose callback observes again would be called in each frame,
    //    with an error each time. Blink (ResizeObserver::observeInternal),
    //    Gecko (ResizeObserver::Observe) and WebKit
    //    (ResizeObserver::observeInternal) return here.
    for (internal.observations.items()) |*observation| {
        if (observation.target.instance == target and observation.target.isLive() and observation.observed_box == observed_box) return;
    }
    const replaced = removeObservation(internal, target);
    // 3-4. A new ResizeObservation(target, observedBox), added.
    internal.observations.append(runtime.allocatorOf(instance), .{ .target = same_object.Link.to(target), .observed_box = observed_box }) catch |err| {
        if (replaced) holdWhileObserving(instance, internal);
        return err;
    };
    dom.intersection_targets.noteObserved(target);
    // An observer that could not be kept observes nothing (lane traceerr1).
    keepWhileObserving(instance, internal) catch |err| {
        endObservation(internal, internal.observations.len - 1);
        holdWhileObserving(instance, internal);
        return err;
    };
    // The observation is delivered at the next rendering opportunity of the
    // target's document.
    if (interfaces.Node.get_ownerDocument(target) catch null) |document| dom.update_the_rendering.requestFrame(document);
}

/// unobserve(target)
pub fn call_unobserve(instance: *runtime.Instance, target: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance);
    // 1-3. The observation whose target is target, removed if found.
    _ = removeObservation(internal, target);
    holdWhileObserving(instance, internal);
}

// The same as direct members (codegen/direct_members.zig): of an element, and observe() with no options. One that fails has
// left what it found, and the generic call says why.

pub fn direct_observe(observer: dom.ToWrite(State), target: *dom.NodeBase, _: dom.Omitted) error{AskGeneric}!void {
    if (target.node_type != dom.NodeBase.ELEMENT_NODE) return error.AskGeneric;
    call_observe(observer.instance, target.instance(), .notPassed()) catch return error.AskGeneric;
}

pub fn direct_unobserve(observer: dom.ToWrite(State), target: *dom.NodeBase) error{AskGeneric}!void {
    if (target.node_type != dom.NodeBase.ELEMENT_NODE) return error.AskGeneric;
    call_unobserve(observer.instance, target.instance()) catch return error.AskGeneric;
}

pub fn direct_disconnect(observer: dom.ToWrite(State)) error{AskGeneric}!void {
    observeNothing(observer.instance, getInternal(observer.instance));
}

/// Take the observation of `target` off [[observationTargets]]; whether there
/// was one. What the observer holds while it observes is the caller's
/// (`holdWhileObserving`).
fn removeObservation(internal: *InternalState, target: *runtime.Instance) bool {
    for (internal.observations.items(), 0..) |observation, i| {
        if (observation.target.instance == target and observation.target.isLive()) {
            endObservation(internal, i);
            return true;
        }
    }
    return false;
}

/// The observation at `i` ends, and its target hears that it does.
fn endObservation(internal: *InternalState, i: usize) void {
    dom.intersection_targets.noteUnobserved(internal.observations.orderedRemove(i).target);
}

/// disconnect(): 1. Clear [[observationTargets]]. 2. Clear [[activeTargets]].
pub fn call_disconnect(instance: *runtime.Instance) anyerror!void {
    observeNothing(instance, getInternal(instance));
}

/// The observer observes nothing from now on: no observation, no active or
/// skipped target, and nothing it held while it observed.
fn observeNothing(instance: *runtime.Instance, internal: *InternalState) void {
    for (internal.observations.items()) |observation| dom.intersection_targets.noteUnobserved(observation.target);
    internal.observations.len = 0;
    internal.active.clearRetainingCapacity();
    internal.skipped = false;
    holdWhileObserving(instance, internal);
}

// ============================================================================
// Lifetime
// ============================================================================

/// 3.5: alive while observing - the observer's own wrapper kept (one keep)
/// and on its Browser's list while it observes anything.
///
/// `keepWhileObserving` takes the keep when observing begins (observe), and
/// fails - taking none - when the engine could not record it (lane
/// traceerr1); `holdWhileObserving` follows the list after any change.
///
/// An observer that observes nothing keeps no storage for what it observed
/// (node650, GitHub #650): script drops an observer after it disconnects it -
/// while it observes, the keep holds it - so a list's kept capacity waited
/// for a collection with every dropped observer, and V8 is told what an
/// observer holds when its wrapper is made, before observe() grows a list.
/// Measured on 100,000 kept observers: 614 bytes each once observed and
/// disconnected, 413 when only constructed. Its active targets are among its
/// targets, so there is none of them either. Nothing reads the lists here: a
/// broadcast is done with an observer's before it calls the callback, and no
/// script runs while a gather or a broadcast walks them. Blink's disconnect
/// swaps its list for an empty one (observations_.Swap, core/
/// resize_observer/resize_observer.cc), and Gecko's moves its active targets
/// out (std::move(mActiveTargets), dom/base/ResizeObserver.cpp).
fn keepWhileObserving(instance: *runtime.Instance, internal: *InternalState) engine.Error!void {
    if (internal.observations.len > 0 and !internal.kept_alive) {
        try engine.keepPlatformObjectAliveChecked(instance);
        internal.kept_alive = true;
    }
    holdWhileObserving(instance, internal);
}

fn holdWhileObserving(instance: *runtime.Instance, internal: *InternalState) void {
    if (internal.observations.len > 0) {
        const observing = browser_object_lists.of(instance, .resize_observers) catch return;
        observing.add(instance) catch {};
    } else {
        if (internal.kept_alive) engine.releasePlatformObject(instance);
        internal.kept_alive = false;
        const allocator = runtime.allocatorOf(instance);
        internal.observations.clearAndFree(allocator);
        internal.active.clearAndFree(allocator);
        leaveObserving(instance);
    }
}

fn leaveObserving(instance: *runtime.Instance) void {
    const observing = browser_object_lists.existing(instance, .resize_observers) orelse return;
    observing.remove(instance);
}

/// A collected target is observed by nothing.
fn forgetCollectedTargets(instance: *runtime.Instance, internal: *InternalState) void {
    var i: usize = 0;
    var forgot = false;
    while (i < internal.observations.len) {
        if (!internal.observations.items()[i].target.isLive()) {
            _ = internal.observations.orderedRemove(i);
            forgot = true;
        } else i += 1;
    }
    if (forgot) holdWhileObserving(instance, internal);
}

// ============================================================================
// HTML "update the rendering" 16.2.5-16.3 (dom.resize_observations)
// ============================================================================

/// An observer of a snapshot, with its slab generation: a callback may drop
/// the last reference to another observer of the snapshot (it disconnects,
/// so its own keep goes) and a collection free it before its turn.
const Held = struct {
    observer: *runtime.Instance,
    generation: u64,

    /// The observer's state, if it is still the observer the snapshot took.
    fn live(self: Held) ?*InternalState {
        if (runtime.SlabAllocator.generationOf(self.observer) != self.generation) return null;
        return Registry.get(self.observer);
    }
};

/// The observers of `document` - Document.[[resizeObservers]]: those of its
/// realm (an observer belongs to the document of the global it was made in)
/// that observe something, on its Browser's list. A snapshot: callbacks may
/// add or remove observers. OWNED by `allocator`.
fn observersOf(document: *runtime.Instance, allocator: std.mem.Allocator) ?[]Held {
    const observing = browser_object_lists.existing(document, .resize_observers) orelse return null;
    var list: std.ArrayListUnmanaged(Held) = .empty;
    for (observing.slice()) |observer| {
        if (observer.ctx != document.ctx) continue;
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

/// Step 16.2.5-16.3 for `document`.
fn runSteps(document: *runtime.Instance) void {
    const allocator = document.ctx.allocator;
    // 16.2.5. Let depth be 0.
    var depth: usize = 0;
    // 16.2.6. Gather active resize observations at depth depth for doc.
    gather(document, allocator, depth);
    // 16.2.7. While doc has active resize observations:
    while (hasActive(document, allocator)) {
        // 1. Set depth to the result of broadcasting active resize
        //    observations given doc.
        depth = broadcast(document, allocator);
        // 2. Recalculate styles and update layout for doc: the renderer does,
        //    when calculateBoxSize asks it for a box.
        // 3. Gather active resize observations at depth depth for doc.
        gather(document, allocator, depth);
    }
    // What a change has to be news to (html.layout_reads.boxesMoved).
    noteAsked(document, allocator);
    // 16.3. If doc has skipped resize observations, then deliver resize loop
    // error given doc. They wait for the next rendering opportunity, asked for
    // here, as nothing else need change for them: Blink's LocalFrameView::
    // NotifyResizeObservers ("Ensure notifications will get delivered in next
    // cycle"), Gecko's ScheduleResizeObserversNotification after the same
    // error and WebKit's Document::updateResizeObservations do.
    if (hasSkipped(document, allocator)) {
        deliverLoopError(document);
        dom.update_the_rendering.requestFrame(document);
    }
}

/// Every observer of `document` was asked about its targets' boxes as they stand.
fn noteAsked(document: *runtime.Instance, allocator: std.mem.Allocator) void {
    const observers = observersOf(document, allocator) orelse return;
    defer allocator.free(observers);
    for (observers) |held| if (held.live()) |internal| @import("html").layout_reads.askedOf(internal.observations.items());
}

/// 3.4.1 Gather active resize observations at depth.
fn gather(document: *runtime.Instance, allocator: std.mem.Allocator, depth: usize) void {
    const observers = observersOf(document, allocator) orelse return;
    defer allocator.free(observers);
    for (observers) |held| {
        const internal = held.live() orelse continue;
        forgetCollectedTargets(held.observer, internal);
        // 1. Clear [[activeTargets]] and [[skippedTargets]].
        internal.active.clearRetainingCapacity();
        internal.skipped = false;
        // 2. For each observation: active ones deeper than depth are
        //    active, the rest skipped.
        for (internal.observations.items()) |observation| {
            const target = observation.target.instance;
            const current = calculateBoxSize(target, observation.observed_box);
            if (current.inline_size == observation.last_reported.inline_size and current.block_size == observation.last_reported.block_size) continue;
            // CSS Contain 2 4.5: "From the perspective of a ResizeObserver, the skipped
            // contents of an element never change their size", until they are seen
            // again; so of what a closed details holds (Chrome, Firefox; GitHub #1405).
            if (dom.style.engine.isSkipped(target) catch false) continue;
            if (depthOf(target) > depth) {
                internal.active.append(runtime.allocatorOf(held.observer), observation.target) catch {};
            } else internal.skipped = true;
        }
    }
}

/// 3.4.2 Has active resize observations.
fn hasActive(document: *runtime.Instance, allocator: std.mem.Allocator) bool {
    const observers = observersOf(document, allocator) orelse return false;
    defer allocator.free(observers);
    for (observers) |held| if (held.live()) |internal| if (internal.active.items.len > 0) return true;
    return false;
}

/// 3.4.3 Has skipped resize observations.
fn hasSkipped(document: *runtime.Instance, allocator: std.mem.Allocator) bool {
    const observers = observersOf(document, allocator) orelse return false;
    defer allocator.free(observers);
    for (observers) |held| if (held.live()) |internal| if (internal.skipped) return true;
    return false;
}

/// 3.4.5 Broadcast active resize observations: the shallowest broadcast
/// target's depth.
fn broadcast(document: *runtime.Instance, allocator: std.mem.Allocator) usize {
    // 1. Let shallowestTargetDepth be infinity.
    var shallowest: usize = std.math.maxInt(usize);
    const observers = observersOf(document, allocator) orelse return shallowest;
    defer allocator.free(observers);
    // 2. For each observer:
    for (observers) |held| {
        const internal = held.live() orelse continue;
        const observer = held.observer;
        // 1. If [[activeTargets]] is empty, continue.
        if (internal.active.items.len == 0) continue;
        // 2. Let entries be an empty list.
        var entries: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        defer entries.deinit(allocator);
        // 3. For each observation in [[activeTargets]]:
        var zooms: dom.zoom.Reader = .{};
        for (internal.active.items) |link| {
            if (!link.isLive()) continue;
            const observation = findObservation(internal, link.instance) orelse continue;
            // 1-2. Create and populate an entry, add it.
            const made = createEntry(observer.ctx, link.instance, &zooms) orelse continue;
            entries.append(allocator, made.entry) catch {
                runtime.Instance.deinit(made.entry);
                continue;
            };
            // 3. lastReportedSizes = the entry's sizes of the observed box.
            observation.last_reported = switch (observation.observed_box) {
                ._border_box_ => made.border_box,
                ._content_box_ => made.content_box,
                ._device_pixel_content_box_ => made.device_pixel_content_box,
            };
            // 4-5. The shallowest target depth.
            shallowest = @min(shallowest, depthOf(link.instance));
        }
        // 5. Clear [[activeTargets]] (before the callback: it may observe
        //    again).
        internal.active.clearRetainingCapacity();
        // 4. Invoke [[callback]] with entries and observer, observer as the
        //    callback this value; report what it throws.
        invokeCallback(observer, internal, entries.items) catch {};
    }
    // 3. Return shallowestTargetDepth.
    return shallowest;
}

fn findObservation(internal: *InternalState, target: *runtime.Instance) ?*Observation {
    for (internal.observations.items()) |*observation| {
        if (observation.target.instance == target and observation.target.isLive()) return observation;
    }
    return null;
}

const MadeEntry = struct {
    entry: *runtime.Instance,
    border_box: Size,
    content_box: Size,
    device_pixel_content_box: Size,
};

/// 3.4.4 Create and populate a ResizeObserverEntry for `target`, in the
/// observer's realm. Null when it cannot be made.
fn createEntry(realm: runtime.Context, target: *runtime.Instance, zooms: *dom.zoom.Reader) ?MadeEntry {
    // 3-5. The three sizes.
    const box = boxOf(target);
    const vertical = box != null and isVertical(target);
    const border_box = sizeOf(box, vertical, ._border_box_, 1);
    const content_box = sizeOf(box, vertical, ._content_box_, 1);
    const device_pixel_content_box = sizeOf(box, vertical, ._device_pixel_content_box_, if (box != null) devicePixels(target, zooms) else 1);
    // 6-8. contentRect: the content box at (padding left, padding top) -
    // all zero for a target with no layout box (Blink's ResizeObserverEntry
    // for an element with no LayoutObject) and for an inline one.
    const place: platform.Rect = if (box) |b| b.content else .{};
    // (A rectangle of the page: in a vertical text its width is the block size.)
    const width, const height = if (vertical) .{ content_box.block_size, content_box.inline_size } else .{ content_box.inline_size, content_box.block_size };
    const rect = interfaces.DOMRectReadOnly.call_constructor(
        realm,
        webidl.Opt(f64).passed(place.x),
        webidl.Opt(f64).passed(place.y),
        webidl.Opt(f64).passed(width),
        webidl.Opt(f64).passed(height),
    ) catch return null;
    const rect_generation = runtime.SlabAllocator.generationOf(rect);
    const entry = interfaces.ResizeObserverEntry.initWith(realm.allocator, realm, .{
        .target = target,
        .content_rect = rect,
        .border_box = border_box,
        .content_box = content_box,
        .device_pixel_content_box = device_pixel_content_box,
    }) catch {
        rect.releaseIfUnwrapped(rect_generation);
        return null;
    };
    return .{ .entry = entry, .border_box = border_box, .content_box = content_box, .device_pixel_content_box = device_pixel_content_box };
}

/// 3.4.5 step 2.4: invoke the callback with the entries as a sequence.
fn invokeCallback(observer: *runtime.Instance, internal: *InternalState, entries: []const *runtime.Instance) !void {
    if (entries.len == 0) return;
    const traced = internal.callback orelse {
        for (entries) |entry| runtime.Instance.deinit(entry);
        return;
    };
    // A collected callback (no trace reached its observer) delivers nothing.
    if (traced.hold.isEmpty()) {
        for (entries) |entry| runtime.Instance.deinit(entry);
        return;
    }
    const callback = traced.asFunction();
    const realm = observer.ctx;
    const allocator = runtime.allocatorOf(observer);
    // The entries are handed to the generated invoker, which makes them a
    // sequence<ResizeObserverEntry> in the callback's realm and world (WebIDL
    // invoke steps 5 and 10) - each wrap hands an entry to its wrapper cache.
    // After the call, on every path, the entries nothing wrapped are freed
    // (dom.callback_sequences.HandedObjects): freeing all of them when the
    // sequence failed part-way freed the wrapped ones twice.
    var handed: dom.callback_sequences.HandedObjects = undefined;
    handed.init(allocator, entries) catch |err| {
        dom.callback_sequences.HandedObjects.freeAllUnhanded(entries);
        return err;
    };
    defer handed.end();
    // Traced from the observer while the invoker converts them; cleared
    // before `handed.end()` frees what is left.
    internal.delivering = entries;
    defer internal.delivering = &.{};
    const returned = try callbacks.call.ResizeObserverCallback.invoke(realm, &callback, .{ .value = .{ .instance = observer } }, .{
        .entries = entries,
        .observer = observer,
    }, .{ .report = @import("html").report_exception.realmReporter(realm) }, allocator);
    switch (returned) {
        .normal => |held| held.release(allocator),
        .throw => |thrown| thrown.release(),
    }
}

/// 3.4.6 Deliver resize loop error notification: an ErrorEvent whose message
/// is "ResizeObserver loop completed with undelivered notifications.",
/// reported for the document's global (Chrome, Firefox and Safari use this
/// message, with no error value).
fn deliverLoopError(document: *runtime.Instance) void {
    const record = document.ctx.getRealm() orelse return;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    const info: runtime.ErrorInfo = .{
        .message = "ResizeObserver loop completed with undelivered notifications.",
        .filename = "",
        .lineno = 0,
        .colno = 0,
        .error_value = null,
        .muted = false,
    };
    _ = @import("html").report_exception.reportErrorInfo(global, &info, .{ .no_script = true });
}

// ============================================================================
// CSS: depth and box sizes
// ============================================================================

/// 3.4.7 Calculate depth for node: the number of nodes on the parent path
/// from `node` to the root of its flattened tree - each step the node's
/// assigned slot, else its parent, a shadow root's host for a shadow root's
/// child (Blink's ResizeObservation::TargetDepth walks FlatTreeTraversal's
/// parents alike). Only the comparison between depths matters.
fn depthOf(node: *runtime.Instance) usize {
    var depth: usize = 0;
    var current: ?*runtime.Instance = node;
    while (current) |n| : (depth += 1) current = flatParentOf(n);
    return depth;
}

fn flatParentOf(node: *runtime.Instance) ?*runtime.Instance {
    if (dom.shadow_dom_algorithms.assignedSlotOf(node)) |slot| return slot;
    const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return null;
    if (parent.vtable == &interfaces.ShadowRoot.vtable) return interfaces.ShadowRoot.get_host(parent) catch null;
    return parent;
}

/// The target's box as its document's renderer lays it out, or null when it
/// has none.
fn boxOf(target: *runtime.Instance) ?platform.ContentBox {
    const reads = @import("html").layout_reads;
    var box = (if (reads.isShown(target)) reads.contentBox(target) else null) orelse return null;
    // (In px of its own: `devicePixels` has them in the page's again. A shape in a drawing has them in the drawing's units, which are its own.)
    const zoom = if (reads.isDrawn(target)) 1 else dom.zoom.used(target);
    if (zoom == 1) return box;
    box.offset.width /= zoom;
    box.offset.height /= zoom;
    inline for (.{ "x", "y", "width", "height" }) |side| @field(box.content, side) /= zoom;
    return box;
}

/// Whether the target's writing mode is vertical: its inline axis is the
/// vertical one.
fn isVertical(target: *runtime.Instance) bool {
    const style_hold = (dom.style.engine.computedStyle(target, null) catch return false) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    return style.keyword(.writing_mode) != .horizontal_tb;
}

/// 3.4.8 Calculate box size, given target and observed box. A target with
/// no layout box - every target, without a platform that lays out - is 0x0.
fn calculateBoxSize(target: *runtime.Instance, observed_box: Box) Size {
    const box = boxOf(target) orelse return .{};
    var zooms: dom.zoom.Reader = .{};
    return sizeOf(box, isVertical(target), observed_box, if (observed_box == ._device_pixel_content_box_) devicePixels(target, &zooms) else 1);
}

/// `calculateBoxSize` of a target whose box is `found`; `pixels` of the
/// device are in one of its CSS pixels.
fn sizeOf(found: ?platform.ContentBox, vertical: bool, observed_box: Box, pixels: f64) Size {
    const box = found orelse return .{};
    // A non-replaced inline element's sizes are empty (section 3.1; Blink's
    // ComputeZoomAdjustedBox measures only a LayoutBox, not a LayoutInline).
    if (box.inline_box) return .{};
    // The physical size of the observed box.
    const size: platform.Size = switch (observed_box) {
        // 1. border-box: the border area's dimensions.
        ._border_box_ => box.offset,
        // 2. content-box: the content area's dimensions: the box's own - never
        //    from the client rect, which CSSOM View makes the viewport's for
        //    the root (no-quirks) and the body (quirks). Blink
        //    (ResizeObserverUtilities::ComputeZoomAdjustedBox, the
        //    LayoutBox's ContentSize), Gecko (ResizeObserver.cpp
        //    CalculateBoxSize, the frame's content rect) and WebKit
        //    (ResizeObservation::computeObservedSizes, the renderer's
        //    content box) all measure the element's own box.
        ._content_box_ => .{ .width = box.content.width, .height = box.content.height },
        // 3. device-pixel-content-box: the content area's in integral device
        //    pixels.
        ._device_pixel_content_box_ => .{ .width = @round(box.content.width * pixels), .height = @round(box.content.height * pixels) },
    };
    // inlineSize is the length in the inline axis, blockSize in the block
    // axis: a vertical writing mode swaps them.
    if (vertical) return .{ .inline_size = size.height, .block_size = size.width };
    return .{ .inline_size = size.width, .block_size = size.height };
}

/// How many pixels of the device one CSS pixel of `target` is: its zoom
/// counts, which its other sizes leave out (CSS Viewport 1 4; WPT
/// resize-observer/zoom.html).
fn devicePixels(target: *runtime.Instance, zooms: *dom.zoom.Reader) f64 {
    return devicePixelRatioOf(target) * (zooms.of(target) catch 1);
}

fn devicePixelRatioOf(target: *runtime.Instance) f64 {
    const record = target.ctx.getRealm() orelse return 1;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return 1));
    return interfaces.Window.get_devicePixelRatio(window) catch 1;
}
