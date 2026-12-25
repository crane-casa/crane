//! Implementation for AbortSignal interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-abortsignal
//!
//! AbortSignal represents a signal that can be used to abort operations.
//! When an AbortController's abort() method is called, its signal becomes aborted.

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const invariant = @import("invariant");
const AbortSignal = interfaces.AbortSignal;
const infra = @import("infra");

pub const State = AbortSignal.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
    AbortError,
};

/// A signal held weakly - as a signal's source and dependent signals are,
/// "weak sets" in DOM - by (address, slab generation): a collected signal's
/// slot can be reissued, and then the address means someone else.
const SignalRef = struct {
    instance: *runtime.Instance,
    generation: u64,

    fn of(instance: *runtime.Instance) SignalRef {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    /// The signal, if it is still the one this refers to.
    fn get(self: SignalRef) ?*runtime.Instance {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
        return self.instance;
    }
};

/// Internal state for AbortSignal
///
/// Spec: https://dom.spec.whatwg.org/#abortsignal
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState): a
    /// signal is one block.
    pub const embedded_in_state = true;
    /// Every signal's wrapper has a place for its reason
    /// (runtime.lifetime.tracedFieldsOf; `reason_in_wrapper`).
    pub const traced_fields: u8 = 1;

    /// The abort reason, where the signal's wrapper has it not
    /// (`reason_in_wrapper`): one that needs no handle, or a traced hold of a
    /// signal that has no wrapper yet, for which its realm's list of unwrapped
    /// owners names it to the collector (engine.keepValueTracedFor), and its
    /// wrapper after that (`traceHeldNodes`). No root: a reason of another
    /// realm, or one reaching the signal, kept them alive for as long as the
    /// signal's instance lived. Blink: AbortSignal::abort_reason_ is a
    /// TraceWrapperV8Reference.
    reason: engine.TracedValueHold = .undefined,

    /// DOM § 3.3 "abort algorithms": run, in order, when the signal is aborted.
    abort_algorithms: abort_algorithms.List = .{},

    /// The signals that this one follows, where it is a dependent one, or that
    /// follow it: "source signals" and "dependent signals" (DOM § 3.3). None has
    /// both, for what one of `any()` follows are the sources of those that it is
    /// made from ("create a dependent abort signal" step 4.2), which follow
    /// nobody. Most often one or two, which are here: a request's time limit,
    /// and the button that cancels it.
    linked: infra.InPlaceList(SignalRef, 2) = .{},
    /// A hold of the signal's own wrapper, for others to trace: its source
    /// signals, while it is a dependent one that has something to do when it is
    /// aborted (`keepBySources`); the signals that follow it, while it waits for
    /// its time to be over (`link`).
    kept: ?engine.TracedValueHold = null,
    /// How many of its dependent signals are kept so.
    kept_dependents: u32 = 0,

    /// Whether the signal's wrapper has the reason, in its place
    /// `reason_place`, and `reason` nothing: a signal that has a wrapper when
    /// it is aborted, as most have, a page's. V8 takes a traced hold for a root
    /// in a young collection: the reasons of the requests that a page had done
    /// with, each with its stack, all lived through one, and died in the next
    /// (GitHub #928).
    reason_in_wrapper: bool = false,
    /// Whether the signal is aborted: "abort reason is not undefined". Kept
    /// as its own flag because a reason can itself be the value undefined
    /// only in a signal made before any reason existed.
    aborted: bool = false,
    /// "dependent" (DOM § 3.3).
    dependent: bool = false,

    /// Where AbortSignal.timeout()'s time is counted, until its steps run or
    /// never will.
    timeout: enum(u8) {
        none,
        /// Given a Window: `timeout_at` is the key of its entry in the window's
        /// map of active timers (dom.window_documents.TimeoutSteps).
        window,
        /// Given a worker's global: its realm's timer; `timeout_at` is the id.
        timer,
    } = .none,
    /// Whether the signal is held for that (`keepByTimer`).
    kept_by_timer: bool = false,
    timeout_at: u64 = 0,

    /// "Source signals".
    inline fn sources(self: *InternalState) []SignalRef {
        return if (self.dependent) self.linked.items() else &.{};
    }

    /// "Dependent signals".
    inline fn followers(self: *InternalState) []SignalRef {
        return if (self.dependent) &.{} else self.linked.items();
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the abort
    /// reason; the dependent signals that this one, aborted, would run abort
    /// steps of (`keepBySources`); and those it follows that wait for their
    /// time to be over: nothing else may hold one, and it is this one's to hear
    /// of. In the collection's atomic pause: read-only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = getInternal(instance) orelse return;
        internal.reason.trace(tracer);
        if (internal.kept_dependents != 0) for (internal.followers()) |ref| {
            const dependent = getInternal(ref.get() orelse continue) orelse continue;
            if (dependent.kept) |hold| hold.trace(tracer);
        };
        for (internal.sources()) |ref| {
            const source = getInternal(ref.get() orelse continue) orelse continue;
            if (source.timeout != .none) if (source.kept) |hold| hold.trace(tracer);
        }
    }

    /// runtime.VTable.ends_plainly: no algorithm, and no time that is counted
    /// but by an entry of its window's map, which holds nothing of it: what is
    /// left is that, its reason, and the list of the signals it is linked with,
    /// none of which is told (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "reason", "abort_algorithms", "linked", "kept", "kept_dependents", "reason_in_wrapper", "aborted", "dependent", "timeout", "kept_by_timer", "timeout_at" });
        }
        const self: *const InternalState = &state._embedded;
        return self.abort_algorithms.isUntouched() and self.kept == null and
            (self.timeout == .none or (self.timeout == .window and !self.kept_by_timer));
    }

    pub fn letGo(state: anytype, _: ?*runtime.gc.DeferredTeardown, instance: *runtime.Instance) void {
        const self: *InternalState = &state._embedded;
        // (A list in place is nothing to give back.)
        if (self.linked.block_capacity != 0) self.linked.clearAndFree(runtime.allocatorOf(instance));
        if (self.timeout == .window) {
            // One that is not taken out had `dropped` told already.
            _ = window_documents.cancelTimeoutSteps(@intCast(self.timeout_at));
            self.timeout = .none;
        }
        self.reason.release();
        self.reason = .undefined;
    }
};

const Registry = runtime.OwnState(State, InternalState);

const reason_place = abort_algorithms.reason_place;

/// Set `signal`'s abort reason, which it has not got yet, to `reason`
/// (borrowed). One the engine cannot keep leaves it undefined.
fn keepReason(signal: *runtime.Instance, internal: *InternalState, reason: runtime.JSValue) void {
    invariant.assert(internal.reason == .undefined and !internal.reason_in_wrapper, @src());
    if (engine.TracedValueHold.byValue(reason)) |kept| {
        internal.reason = kept;
        return;
    }
    internal.reason_in_wrapper = engine.keepValueInPlace(signal, reason_place, reason);
    if (!internal.reason_in_wrapper) internal.reason = engine.keepValueTracedFor(signal, signal.ctx, reason) catch .undefined;
}

/// `signal`'s abort reason, a hold of the caller's own.
fn reasonOf(signal: *runtime.Instance, internal: *const InternalState) !engine.Owned {
    if (!internal.reason_in_wrapper) return engine.retainValue(signal.ctx, internal.reason.value());
    return engine.valueInPlace(signal, reason_place) orelse .{ .value = .undefined };
}

/// `dom.abort_algorithms.signalAbortInPlace`: of a new signal, "signal abort" is step 2 alone, which the binding has done.
fn signalAbortInPlace(signal: *runtime.Instance) void {
    const internal = getInternal(signal) orelse return;
    invariant.assert(!internal.aborted and internal.reason == .undefined, @src());
    internal.aborted = true;
    internal.reason_in_wrapper = true;
}

/// An abort algorithm (DOM § 3.3): `run(ctx)` once, when the signal aborts.
/// Identified by `ctx` for removal.
pub const AbortAlgorithm = abort_algorithms.Algorithm;

/// The hook other specifications reach these through (no IDL member adds an
/// abort algorithm, so they cannot go through the interface).
const abort_algorithms = @import("dom").abort_algorithms;
const event_listener_changes = @import("dom").event_listener_changes;
const event_listener_types = @import("dom").event_listener_types;
const window_documents = @import("dom").window_documents;

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Registry.get(instance);
}

/// DOM § 3.3 "add an algorithm to an AbortSignal": does nothing when the
/// signal is already aborted. So none is added while the abort steps run: the
/// signal was aborted before they began ("signal abort" steps 2 and 4.1.1).
fn addAlgorithm(instance: *runtime.Instance, algorithm: AbortAlgorithm) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    // Step 1: If signal is aborted, then return.
    if (internal.aborted) return;
    // Step 2: Append algorithm to signal's abort algorithms.
    try internal.abort_algorithms.add(runtime.allocatorOf(instance), algorithm);
    settleKeeps(instance, internal);
}

/// DOM § 3.3 "remove an algorithm from an AbortSignal". While the abort steps
/// run, one they have not come to is still the signal's, and is not run once
/// it is removed.
fn removeAlgorithm(instance: *runtime.Instance, ctx: *anyopaque) void {
    _ = removeListedAlgorithm(instance, ctx);
}

/// DOM § 3.3 "remove an algorithm from an AbortSignal", for an owner that
/// frees the algorithm's context once it is off the signal
/// (dom.abort_algorithms.removeListed): whether `ctx`'s algorithm was still
/// in signal's abort algorithms, and then it never runs. Those the abort steps
/// have begun are not (`runAbortSteps`).
fn removeListedAlgorithm(instance: *runtime.Instance, ctx: *anyopaque) bool {
    const internal = getInternal(instance) orelse return false;
    if (!internal.abort_algorithms.remove(ctx)) return false;
    settleKeeps(instance, internal);
    return true;
}

/// DOM 3.2.1 "Garbage collection": "A non-aborted dependent AbortSignal object
/// must not be garbage collected while its source signals is non-empty and it
/// has registered event listeners for its abort event or its abort algorithms
/// is non-empty." After any of these changed for `signal`.
///
/// What would abort it keeps it: each of its source signals traces the hold it
/// has of its own wrapper meanwhile (`InternalState.traceHeldNodes`). No root:
/// with sources nobody can reach, which nobody can abort, it goes too. Gecko's
/// source signals keep their dependent ones, always (dom/abort/AbortSignal.cpp
/// mDependentSignals); WebKit finds such a signal reachable while it has a
/// source signal (bindings/js/JSAbortSignalCustom.cpp
/// isReachableFromOpaqueRoots); Blink lists it with its execution context until
/// no source of it is left (core/dom/abort_signal_registry.h).
fn keepBySources(signal: *runtime.Instance, internal: *InternalState) void {
    if (!internal.dependent) return;
    const wanted = !internal.aborted and internal.linked.len > 0 and
        (internal.abort_algorithms.count() > 0 or isHeard(signal));
    if (wanted == (internal.kept != null)) return;
    if (internal.kept) |hold| {
        internal.kept = null;
        hold.release();
    } else {
        // Out of memory, it is as collectable as with nothing to do; the next
        // change tries again.
        internal.kept = engine.keepValueTraced(signal.ctx, .{ .instance = signal }) catch return;
    }
    for (internal.sources()) |ref| {
        const source = ref.get() orelse continue;
        const source_internal = getInternal(source) orelse continue;
        if (wanted) source_internal.kept_dependents += 1 else source_internal.kept_dependents -= 1;
        keepByTimer(source, source_internal);
    }
}

/// DOM 3.2 timeout(milliseconds), step 3: "For the duration of this timeout, if
/// signal has any event listeners registered for its abort event, there must be
/// a strong reference from global to signal." So too with an abort algorithm,
/// and as the source of a signal that has something to do itself, which hears
/// that the time is over from this one alone. After any of these changed for
/// `signal`, whose time is counted.
///
/// With nothing to do it is any other object of the page's: it goes with
/// script's last reference, or the last of a signal that follows it (`link`),
/// and its timer with it. It was held from the start, before it had a wrapper,
/// whoever listened: a page that gives each of its requests a timeout kept
/// every signal until its time was over, and its wrapper was made the long way.
/// WebKit's rule is this one, the standard's (bindings/js/JSAbortSignalCustom.cpp
/// isReachableFromOpaqueRoots asks for an active timer and a listener); Blink's
/// timer holds its signal always (core/dom/abort_signal.cc AbortSignal::timeout,
/// WrapPersistent), and Gecko's too (dom/abort/AbortSignal.cpp
/// AbortSignalTimeoutHandler). GitHub #947.
fn keepByTimer(signal: *runtime.Instance, internal: *InternalState) void {
    if (internal.timeout == .none) return;
    const wanted = internal.kept_dependents != 0 or internal.abort_algorithms.count() > 0 or isHeard(signal);
    if (wanted == internal.kept_by_timer) return;
    // Out of memory, it is as collectable as with nothing to do; the next
    // change tries again.
    if (wanted) engine.keepPlatformObjectAliveChecked(signal) catch return else releasePendingActivity(signal);
    internal.kept_by_timer = wanted;
}

/// What `signal` has to do when it is aborted has changed.
fn settleKeeps(signal: *runtime.Instance, internal: *InternalState) void {
    keepBySources(signal, internal);
    keepByTimer(signal, internal);
}

/// dom.event_listener_changes: the event listener list of `target` changed, a
/// dependent signal with a source (`createDependentAbortSignal`) or one whose
/// time is counted (`call_static_timeout`).
fn listenersChanged(target: *runtime.Instance) void {
    settleKeeps(target, getInternal(target) orelse return);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Nobody can hold a signal to add an algorithm to before one exists.
    abort_algorithms.install(.{ .add = addAlgorithm, .remove = removeAlgorithm, .remove_listed = removeListedAlgorithm, .create_dependent = createDependentAbortSignal, .make_dependent = makeDependent, .signal_abort = signalAbort, .signal_abort_in_place = signalAbortInPlace });
    event_listener_changes.installStep(&listenersChanged);
}

/// AbortSignal's own construction steps: the generated chain runs
/// EventTarget's first (an AbortSignal is an EventTarget: `abort` is fired at
/// it and heard).
///
/// The bytes of a new State are zeros, and so is a new signal's but for what is
/// written here: all of it was copied from the program's memory each time.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    const internal = Registry.createFor(StateType, instance);
    if (comptime !runtime.newIsZeroed(InternalState, &.{ "reason", "abort_algorithms", "linked" })) @compileError("a new AbortSignal's state is not zeros any more: write what differs");
    if (comptime builtin.mode == .debug) invariant.assert(std.mem.allEqual(u8, std.mem.asBytes(internal), 0), @src());
    internal.reason = .undefined;
    internal.abort_algorithms = .{};
    internal.linked = .{};
}

/// A new AbortSignal in `ctx`'s realm.
fn newSignal(ctx: runtime.Context) !*runtime.Instance {
    return AbortSignal.init(ctx.allocator, ctx);
}

/// AbortSignal's own teardown: the generated chain runs EventTarget's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    const allocator = runtime.allocatorOf(instance);
    // A signal freed before script saw it is on its realm's list, with a reason
    // (`keepReason`) or a source whose time is counted (`link`).
    if (internal.reason == .traced or internal.sources().len != 0) engine.forgetUnwrappedTracedOwner(instance);
    internal.reason.release();
    internal.reason = .undefined;
    // A signal that dies unaborted never runs these; their owners gave them to
    // the signal, so it hands each back to be freed.
    while (internal.abort_algorithms.next()) |algorithm| {
        if (algorithm.drop) |drop| drop(algorithm.ctx);
    }
    internal.abort_algorithms.clearAndFree(allocator);
    internal.linked.deinit(allocator);
    cancelTimeout(instance, internal);
    if (internal.kept) |hold| hold.release();
    internal.kept = null;
    Registry.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Getter for aborted
///
/// Spec: "return true if this is aborted; otherwise false."
pub fn get_aborted(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidState;
    return internal.aborted;
}

/// `get_aborted`, a direct member (codegen direct_members.zig): of every signal - one that is torn down is not aborted - so that
/// V8's optimized code can ask it with no callback behind (engines/v8 direct_members.fastOf).
pub fn direct_aborted(state: *const State) bool {
    return if (Registry.ofState(state)) |internal| internal.aborted else false;
}

/// Getter for reason
///
/// Spec: "return this's abort reason."
pub fn get_reason(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance) orelse return error.InvalidState;
    // The signal keeps its reason; the binding gets a hold of its own.
    return (try reasonOf(instance, internal)).take();
}

/// `signal.reason`, a direct member (codegen direct_members.zig): a page's signals have it in their wrappers, where V8 has only to read a
/// field; the getter's two handles, made and let go of, were 1,200 of a read's 1,500 instructions (GitHub #928).
pub fn direct_reason(state: *const State) error{AskGeneric}!engine.KeptValue {
    const internal = Registry.ofState(state) orelse return error.AskGeneric;
    return if (internal.reason_in_wrapper) .{ .in_place = reason_place } else .{ .value = internal.reason.value() };
}

/// Static operation: any(signals)
///
/// Spec: "return the result of creating a dependent abort signal from
/// signals using AbortSignal and the current realm."
///
/// The binding converted `sequence<AbortSignal>` - any iterable, each item an
/// AbortSignal (its interface_arguments entry) - and keeps each signal's
/// wrapper until this returns (GitHub #505).
pub fn call_static_any(instance: *runtime.Instance, signals: []const *runtime.Instance) anyerror!*runtime.Instance {
    for (signals) |signal| {
        if (signal.stateAs(State) == null) return error.TypeError;
    }
    return createDependentAbortSignal(instance.ctx, signals);
}

/// The same, answered from the call's own words where a page's script passes an Array of a few signals (codegen direct_members.zig
/// `statics`): the binding read them where the Array has them. The iterator's steps, a handle for each signal and a block for the list of
/// them were 2,000 of the 6,900 instructions of `AbortSignal.any([signal])` (GitHub #927).
pub fn direct_static_any(realm: runtime.Context, signals: []const @import("dom").WithState(State)) error{AskGeneric}!*runtime.Instance {
    return createDependentOf(realm, signals) catch error.AskGeneric;
}

// The message of timeout()'s reason, as abort()'s is chosen (dom.abort_algorithms
// `default_message`): Chrome "signal timed out", Firefox and Safari "The
// operation timed out.": theirs. tests/wpt/crane/react1-abort-reason-messages.html.
const default_timeout_message = "The operation timed out.";

/// End the pending-activity hold that `keepByTimer` took of `signal`.
fn releasePendingActivity(signal: *runtime.Instance) void {
    engine.releasePlatformObject(signal);
}

/// Static operation: abort(reason)
///
/// Spec: "1. Let signal be a new AbortSignal object. 2. Set signal's abort
/// reason to reason if it is given; otherwise to a new "AbortError"
/// DOMException. 3. Return signal."
pub fn call_static_abort(instance: *runtime.Instance, reason: webidl.Opt(runtime.JSValue)) anyerror!*runtime.Instance {
    const signal = try newSignal(instance.ctx);
    errdefer runtime.gc.releaseOwned(signal);
    const internal = getInternal(signal).?;
    keepReason(signal, internal, try reasonOrDefault(signal, if (reason.was_passed) reason.value else runtime.JSValue.jsUndefined));
    internal.aborted = true;
    return signal;
}

/// Static operation: timeout(milliseconds)
///
/// Spec: "1. Let signal be a new AbortSignal object. 2. Let global be
/// signal's relevant global object. 3. Run steps after a timeout given
/// global, "AbortSignal-timeout", milliseconds, and the following step: queue
/// a global task on the timer task source given global to signal abort given
/// signal and a new "TimeoutError" DOMException. 4. Return signal."
///
/// What holds the signal meanwhile is `keepByTimer`'s to say.
pub fn call_static_timeout(instance: *runtime.Instance, milliseconds: u64) anyerror!*runtime.Instance {
    const signal = try newSignal(instance.ctx);
    errdefer runtime.gc.releaseOwned(signal);
    const internal = getInternal(signal).?;
    // What keeps it asks what listens to it.
    try event_listener_changes.watch(signal);
    // Step 3, given a Window: an entry of its map of active timers
    // (dom.window_documents.startTimeoutSteps; browser/Context.zig
    // StepTimer) - held while its document is not fully active, as step 4.1
    // says, and cleared with the map when the document unloads or is
    // destroyed ([ruling keepaudit1-7]).
    switch (window_documents.startTimeoutSteps(signal.ctx, milliseconds, &window_steps, signal)) {
        .started => |key| {
            internal.timeout = .window;
            internal.timeout_at = key;
            return signal;
        },
        // A Window whose document is gone: step 4.1 waits for a document
        // fully active again, which never comes - nothing is armed, and
        // nothing holds the signal for steps that never run.
        .never => return signal,
        .elsewhere => {},
    }
    // Given a worker's global (or a realm with no map of its own): the
    // realm's timer, whose clock stands still while the worker is suspended
    // (html/worker_event_loop.zig SuspendClock: step 4.1's "the worker is
    // not suspended"). 0 also when the timer cannot promise the drop, and then
    // the signal never times out, as with no timer at all.
    const timer = signal.ctx.timer orelse return signal;
    const id = timer.setTimeoutOwned(milliseconds, &timerFired, signal, &timerDropped);
    if (id == 0) return signal;
    internal.timeout = .timer;
    internal.timeout_at = id;
    return signal;
}

// The timer's steps are given the signal itself, BORROWED: its teardown takes
// them off (`cancelTimeout`), so none runs for one that is gone. They are run
// or dropped once:
// - given a Window, an entry of its map of active timers: `completed` when its
//   task runs, `cleared` when the map is cleared (its document unloads or is
//   destroyed, its window ends: the hold ends then, while the realm stands),
//   `dropped` when its task or timer is;
// - given a worker's global, its realm's timer: `timerFired` when it fires,
//   `timerDropped` when the timer manager ends with it armed (its event loop is
//   gone; lane tl1, docs/lessons/architecture-a-task-queued-on-a-loop-that-
//   never-runs-again-leaks-its-data.md). A realm ends before its loop's timers
//   do (Browser.deinit ends the page's realms, then the loop; a worker's thread
//   its realm, its agent, then its loop: WorkerThread.main steps c-e), so the
//   signal has normally gone by then.
const window_steps: window_documents.TimeoutSteps = .{ .completed = completed, .cleared = cleared, .dropped = dropped };

fn signalOf(data: *anyopaque) *runtime.Instance {
    return @ptrCast(@alignCast(data));
}

/// The window's map entry completed: its task runs (step 3's "queue a global
/// task on the timer task source given global"), with its realm's document fully
/// active.
fn completed(data: *anyopaque) void {
    timeIsOver(signalOf(data));
}

fn timerFired(data: ?*anyopaque) void {
    timeIsOver(signalOf(data orelse return));
}

/// The window's map was cleared before the timeout completed - its document
/// unloaded or was destroyed, its window ended: HTML "run steps after a timeout"
/// never completes for a document that is not fully active again, so the signal
/// never aborts, and the timer's hold on it ends now, while the realm stands (a
/// removed frame's AbortSignal.timeout(1e9) lived as long as script held the
/// frame's Window: lane keepaudit1, queue 245). Blink: the delayed task is on the
/// destroyed context's task runner, which never runs it, and its
/// ActiveScriptWrappableManager keeps no wrapper of a destroyed context
/// (ScriptWrappableIsActive).
fn cleared(data: *anyopaque) void {
    const signal = signalOf(data);
    const internal = getInternal(signal) orelse return;
    if (endCounting(internal)) releasePendingActivity(signal);
}

/// The window's map entry was dropped - its task or timer, with its window gone
/// or its loop ending - or the timer manager ended with the timer armed: the
/// steps never run. No engine call is made from a loop's end (a worker's agent
/// has ended by then): the hold goes with the signal's wrapper at its realm's
/// end.
fn dropped(data: *anyopaque) void {
    _ = endCounting(getInternal(signalOf(data)) orelse return);
}

fn timerDropped(data: ?*anyopaque) void {
    dropped(data orelse return);
}

/// The signal's time is counted no more. Whether the timer held it, which is
/// the caller's to end.
fn endCounting(internal: *InternalState) bool {
    const held = internal.kept_by_timer;
    internal.timeout = .none;
    internal.kept_by_timer = false;
    // Those that follow it have no more to hear of it.
    if (internal.kept) |hold| hold.release();
    internal.kept = null;
    return held;
}

/// The steps: they run as a task of the signal's realm, entered from the event
/// loop - a worker's realm with its own agent, and its task ended the worker's
/// way. A realm that has gone runs nothing.
fn timeIsOver(signal: *runtime.Instance) void {
    const internal = getInternal(signal) orelse return;
    // They hold it until they have run: the hold it has, or one of their own.
    if (!endCounting(internal)) engine.keepPlatformObjectAliveChecked(signal) catch return;
    defer releasePendingActivity(signal);
    engine.runTaskInRealm(signal.ctx, abortTimedOut, signal) catch {};
}

/// Signal abort given signal and a new "TimeoutError" DOMException.
fn abortTimedOut(data: ?*anyopaque) void {
    const signal = signalOf(data orelse return);
    // (`timeIsOver` keeps the signal meanwhile.)
    const reason = engine.newDOMException(signal.ctx, "TimeoutError", default_timeout_message) catch return;
    signalAbortWith(signal, .{ .instance = reason }, .by_caller);
}

/// The signal is going: its timer must not fire into it, and nothing holds it
/// for the timer any more. (An entry of the window's map that could not be taken
/// out has been handed to `dropped` already.)
fn cancelTimeout(signal: *runtime.Instance, internal: *InternalState) void {
    const at = internal.timeout_at;
    switch (internal.timeout) {
        .none => return,
        .window => if (!window_documents.cancelTimeoutSteps(@intCast(at))) return,
        .timer => if (signal.ctx.timer) |timer| {
            _ = timer.clearTimeout(at);
        },
    }
    if (endCounting(internal)) releasePendingActivity(signal);
}

/// Operation: throwIfAborted
///
/// Spec: "If this is aborted, then throw this's abort reason."
pub fn call_throwIfAborted(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    if (!internal.aborted) return;
    const reason = try reasonOf(instance, internal);
    defer reason.release();
    try engine.throwValue(instance.ctx, reason.value);
    // In flight: the binding leaves it for the calling script.
    return error.ExceptionPending;
}

/// `call_throwIfAborted`, a direct member (codegen direct_members.zig), of a signal that is not aborted: most calls. The
/// generic callback throws.
pub fn direct_throwIfAborted(state: *const State) error{AskGeneric}!void {
    if (direct_aborted(state)) return error.AskGeneric;
}

// ============================================================================
// DOM § 3.3 algorithms other types reach (AbortController, Fetch, Streams)
// ============================================================================

/// `reason`, or a new "AbortError" DOMException of `signal`'s realm when it is
/// undefined - an optional `any` argument not given. BORROWED: an exception's
/// wrapper is held by nothing until the signal keeps it (`keepReason`), which
/// is to be next.
fn reasonOrDefault(signal: *runtime.Instance, reason: runtime.JSValue) !runtime.JSValue {
    if (!reason.isUndefined()) return reason;
    return .{ .instance = try engine.newDOMException(signal.ctx, "AbortError", abort_algorithms.default_message) };
}

/// `dom.abort_algorithms.signalAbort`: DOM § 3.3 "signal abort", given an
/// optional reason (undefined: not given). AbortController.abort() and the
/// Streams AbortSteps reach it. The reason is borrowed.
fn signalAbort(instance: *runtime.Instance, reason: runtime.JSValue, kept: abort_algorithms.Kept) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    // Step 1: If signal is aborted, then return.
    if (internal.aborted) return;
    // Step 2: Set signal's abort reason to reason if it is given; otherwise
    // to a new "AbortError" DOMException.
    signalAbortWith(instance, reasonOrDefault(instance, reason) catch return error.OutOfMemory, kept);
}

/// "Signal abort" steps 2-6 with the reason decided. `reason` is borrowed;
/// every signal that takes it takes its own handle. `kept`: whether the caller
/// keeps the signal to the end of the steps.
fn signalAbortWith(signal: *runtime.Instance, reason: runtime.JSValue, kept: abort_algorithms.Kept) void {
    const internal = getInternal(signal) orelse return;
    if (internal.aborted) return;
    const listed = internal.followers().len != 0 or internal.abort_algorithms.count() != 0;
    // Nobody waits for it: no step below runs script, or does anything that
    // script can tell.
    if (!listed and !isHeard(signal)) return setReason(signal, internal, reason);
    // Held to the end of the steps, which run script: it may let go of the
    // signal, and an aborted one is kept by nothing else.
    const held = if (kept == .by_caller) null else runtime.ObjectHold.take(signal) catch null;
    defer if (held) |hold| hold.give();
    setReason(signal, internal, reason);
    // Its listeners alone: step 5's last one.
    if (!listed) return fireAbort(signal, kept);

    // Step 3: Let dependentSignalsToAbort be a new list. Held as the signal is:
    // the steps of one may let go of the next, whose own are still to come.
    const allocator = runtime.allocatorOf(signal);
    var to_abort: std.ArrayListUnmanaged(runtime.ObjectHold) = .empty;
    defer {
        for (to_abort.items) |hold| hold.give();
        to_abort.deinit(allocator);
    }
    // Step 4: For each dependentSignal of signal's dependent signals: if it
    // is not aborted, set its abort reason to signal's abort reason and
    // append it.
    for (internal.followers()) |ref| {
        const dependent = ref.get() orelse continue;
        const dependent_internal = getInternal(dependent) orelse continue;
        if (dependent_internal.aborted) continue;
        const hold = runtime.ObjectHold.take(dependent) catch null;
        setReason(dependent, dependent_internal, reason);
        const taken = hold orelse continue;
        to_abort.append(allocator, taken) catch taken.give();
    }

    // Step 5: Run the abort steps for signal.
    runAbortSteps(signal);
    // Step 6: For each dependentSignal of dependentSignalsToAbort, run the
    // abort steps for dependentSignal.
    for (to_abort.items) |hold| if (hold.alive()) runAbortSteps(hold.instance);
}

/// Mark `signal` aborted with its own handle for `reason` (borrowed). A
/// reason the engine cannot hold leaves the signal aborted with undefined.
fn setReason(signal: *runtime.Instance, internal: *InternalState, reason: runtime.JSValue) void {
    internal.aborted = true;
    keepBySources(signal, internal);
    keepReason(signal, internal, reason);
}

/// Whether `signal` has a listener for `abort`, `onabort`'s with them.
fn isHeard(signal: *runtime.Instance) bool {
    return event_listener_types.hears(signal, event_listener_types.known("abort"));
}

/// DOM § 3.3 "run the abort steps" for `signal`, which its caller holds.
fn runAbortSteps(signal: *runtime.Instance) void {
    const internal = getInternal(signal) orelse return;
    // Step 1: For each algorithm of signal's abort algorithms: run algorithm.
    // Where the list is: what one of them does - a sink's abort() is script,
    // and the microtasks behind it run when no other script does - may end the
    // owner of another, which then takes its algorithm off the signal and
    // frees what it runs on (GitHub #819: a pipe). None is added
    // (`addAlgorithm`). Gecko walks its followers so, an array made for being
    // changed under its walk (dom/abort/AbortSignal.cpp AbortSignalImpl::
    // RunAbortSteps). Blink and WebKit run a removed one still, on memory it
    // keeps (core/dom/abort_signal.cc RemoveAlgorithm; dom/AbortSignal.cpp
    // runAbortSteps).
    while (internal.abort_algorithms.next()) |algorithm| algorithm.run(algorithm.ctx);
    // Step 2: Empty signal's abort algorithms.
    internal.abort_algorithms.clearAndFree(runtime.allocatorOf(signal));

    // Step 3: Fire an event named abort at signal. With nobody to hear it
    // there is no event to make.
    if (isHeard(signal)) fireAbort(signal, .unasked);
}

/// "Fire an event named abort at signal", which has a listener for it: trusted
/// (DOM 2.10).
fn fireAbort(signal: *runtime.Instance, kept: abort_algorithms.Kept) void {
    _ = @import("dom").fire_event.fireHeard(signal, "abort", .{}, .{ .target_stays = kept == .by_caller }) catch {};
}

/// DOM § 3.3 "create a dependent abort signal" from `signals`, using
/// AbortSignal, in `ctx`'s realm.
pub fn createDependentAbortSignal(ctx: runtime.Context, signals: []const *runtime.Instance) !*runtime.Instance {
    return createDependentOf(ctx, signals);
}

/// The same of a list of signals, or of one that has each signal's State beside
/// it, as the binding has it.
inline fn createDependentOf(ctx: runtime.Context, signals: anytype) !*runtime.Instance {
    // Step 1: Let resultSignal be a new object implementing signalInterface.
    // (What keeps it asks what listens to it: `keepBySources`.)
    const result = try AbortSignal.initWith(ctx.allocator, ctx, .{ .tells_of_its_listeners = {} });
    errdefer runtime.gc.releaseOwned(result);
    try makeDependentOf(result, getInternal(result).?, signals);
    // Step 5: Return resultSignal.
    return result;
}

/// "Create a dependent abort signal" from `signals`, steps 2 to 4, for
/// `result`, the new object of an heir's.
fn makeDependent(result: *runtime.Instance, signals: []const *runtime.Instance) !void {
    const result_internal = getInternal(result) orelse return error.InvalidState;
    try makeDependentOf(result, result_internal, signals);
    if (result_internal.sources().len != 0) try event_listener_changes.watch(result);
}

inline fn makeDependentOf(result: *runtime.Instance, result_internal: *InternalState, signals: anytype) !void {
    const Given = struct {
        const with_state = std.meta.Elem(@TypeOf(signals)) != *runtime.Instance;

        inline fn internal(signal: anytype) ?*InternalState {
            if (comptime !with_state) return getInternal(signal);
            return @constCast(Registry.ofState(signal.state) orelse return null);
        }

        inline fn instance(signal: anytype) *runtime.Instance {
            return if (comptime with_state) @constCast(signal.instance) else signal;
        }
    };
    // Step 2: For each signal of signals: if signal is aborted, set
    // resultSignal's abort reason to signal's abort reason and return it.
    for (signals) |signal| {
        const internal = Given.internal(signal) orelse continue;
        if (!internal.aborted) continue;
        const reason = try reasonOf(Given.instance(signal), internal);
        defer reason.release();
        result_internal.aborted = true;
        keepReason(result, result_internal, reason.value);
        return;
    }

    // Step 3: Set resultSignal's dependent to true.
    result_internal.dependent = true;

    // Step 4: For each signal of signals:
    const ref_of_result = SignalRef.of(result);
    for (signals) |signal| {
        const internal = Given.internal(signal) orelse continue;
        if (!internal.dependent) {
            // Step 4.1: If signal's dependent is false, append signal to
            // resultSignal's source signals and resultSignal to signal's
            // dependent signals.
            try link(result_internal, ref_of_result, internal, Given.instance(signal));
        } else {
            // Step 4.2: Otherwise, for each sourceSignal of signal's source
            // signals, do the same with sourceSignal. (A source is never
            // aborted - it would have aborted signal - nor dependent.)
            for (internal.sources()) |ref| {
                const source = ref.get() orelse continue;
                const source_internal = getInternal(source) orelse continue;
                try link(result_internal, ref_of_result, source_internal, source);
            }
        }
    }
}

/// Append `source` to the source signals of `result`, a new signal, and that to
/// `source`'s dependent signals - sets, so each at most once.
fn link(result_internal: *InternalState, result: SignalRef, source_internal: *InternalState, source: *runtime.Instance) !void {
    // (Those that it has were appended by the same steps, so each of them stands.)
    for (result_internal.linked.constItems()) |ref| if (ref.instance == source) return;
    try result_internal.linked.append(runtime.allocatorOf(result.instance), SignalRef.of(source));
    const followers = &source_internal.linked;
    if (followers.len == followers.capacity()) try makeRoomForFollower(source, followers);
    followers.appendAssumeCapacity(result);
    // One that waits for its time to be over is kept by those that follow it:
    // script may have let go of it, and they are to hear of that. A request's
    // signal, which script may never see, is traced from its realm meanwhile.
    if (source_internal.timeout == .none) return;
    if (source_internal.kept == null) source_internal.kept = engine.keepValueTraced(source.ctx, .{ .instance = source }) catch return error.OutOfMemory;
    engine.noteUnwrappedTracedOwner(result.instance) catch return error.OutOfMemory;
}

/// Room for one more of the signals that follow `source`, a weak set: a
/// controller the page keeps is followed by a signal for each request of its
/// life. Before the list grows it lets go of those that have gone, and grows
/// only when more than half of it stays.
noinline fn makeRoomForFollower(source: *runtime.Instance, followers: *@FieldType(InternalState, "linked")) !void {
    const items = followers.items();
    const capacity = followers.capacity();
    var live: u32 = 0;
    for (items) |ref| {
        if (ref.get() == null) continue;
        items[live] = ref;
        live += 1;
    }
    followers.len = live;
    if (live * 2 > capacity) try followers.ensureUnusedCapacity(runtime.allocatorOf(source), live);
}
