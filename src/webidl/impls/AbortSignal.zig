//! Implementation for AbortSignal interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-abortsignal
//!
//! AbortSignal represents a signal that can be used to abort operations.
//! When an AbortController's abort() method is called, its signal becomes aborted.

const std = @import("std");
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
///
/// No allocator: what it owns is its Browser's (runtime.allocatorOf).
pub const InternalState = struct {
    /// In the signal's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// Whether the signal is aborted: "abort reason is not undefined". Kept
    /// as its own flag because a reason can itself be the value undefined
    /// only in a signal made before any reason existed.
    aborted: bool = false,

    /// The abort reason: a traced hold, no root - the signal's wrapper names
    /// it to the collector (`traceHeldNodes`), and until the signal has one
    /// its realm's list of unwrapped owners does (engine.keepValueTracedFor).
    /// Held as a root (an engine.Owned), a reason of another realm, or one
    /// reaching the signal, kept them alive for as long as the signal's
    /// instance lived; kept by an edge from the wrapper (engine.traceValue), it
    /// was a private property to find and to add (GitHub #927). Blink:
    /// AbortSignal::abort_reason_ is a TraceWrapperV8Reference.
    reason: engine.TracedValueHold = .undefined,

    /// DOM § 3.3 "abort algorithms": run, in order, when the signal is aborted.
    abort_algorithms: abort_algorithms.List = .{},

    /// "dependent", "source signals" and "dependent signals" (DOM § 3.3):
    /// most often one of either, which is here.
    dependent: bool = false,
    source_signals: infra.FirstInPlaceList(SignalRef) = .{},
    dependent_signals: infra.FirstInPlaceList(SignalRef) = .{},
    /// A hold of the signal's own wrapper, for its source signals to trace,
    /// while it is a dependent one that has something to do when it is aborted
    /// (`keepBySources`).
    kept: ?engine.TracedValueHold = null,

    /// AbortSignal.timeout()'s pending timer, cancelled if the signal goes
    /// first.
    timeout: ?*TimeoutTask = null,

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        // A signal that dies unaborted never runs these; their owners gave
        // them to the signal, so it hands each back to be freed.
        while (self.abort_algorithms.next()) |algorithm| {
            if (algorithm.drop) |drop| drop(algorithm.ctx);
        }
        self.abort_algorithms.clearAndFree(allocator);
        self.source_signals.deinit(allocator);
        self.dependent_signals.deinit(allocator);
        if (self.timeout) |task| task.cancel();
        if (self.kept) |hold| hold.release();
    }

    /// runtime.VTable.ends_plainly: nothing was ever to be done when it is
    /// aborted, the signals that it follows and that follow it have no block,
    /// and no timer waits for it.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "aborted", "reason", "abort_algorithms", "dependent", "source_signals", "dependent_signals", "kept", "timeout" });
        }
        const self: *const InternalState = &state._embedded;
        return self.abort_algorithms.isUntouched() and self.source_signals.block_capacity == 0 and self.dependent_signals.block_capacity == 0 and self.timeout == null;
    }

    /// Its reason, and the hold of its own wrapper: a cell of the engine's each.
    pub fn letGo(state: anytype) void {
        const self: *InternalState = &state._embedded;
        self.reason.release();
        self.reason = .undefined;
        if (self.kept) |hold| hold.release();
        self.kept = null;
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the abort
    /// reason, and the dependent signals that this one, aborted, would run
    /// abort steps of (`keepBySources`). In the collection's atomic pause:
    /// read-only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = getInternal(instance) orelse return;
        internal.reason.trace(tracer);
        for (internal.dependent_signals.items()) |ref| {
            const dependent = getInternal(ref.get() orelse continue) orelse continue;
            if (dependent.kept) |hold| hold.trace(tracer);
        }
    }
};

/// Set `signal`'s abort reason, which it has not got yet, to `reason`
/// (borrowed). One the engine cannot keep leaves it undefined.
fn keepReason(signal: *runtime.Instance, internal: *InternalState, reason: runtime.JSValue) void {
    invariant.assert(internal.reason == .undefined, @src());
    internal.reason = engine.keepValueTracedFor(signal, signal.ctx, reason) catch .undefined;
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

/// Its internal state, in its own generated State (`state._embedded`).
const Own = runtime.OwnState(State, InternalState);

inline fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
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
    keepBySources(instance, internal);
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
    keepBySources(instance, internal);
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
    const wanted = !internal.aborted and internal.source_signals.len > 0 and
        (internal.abort_algorithms.count() > 0 or isHeard(signal));
    if (wanted == (internal.kept != null)) return;
    if (internal.kept) |hold| {
        internal.kept = null;
        hold.release();
    } else {
        // Out of memory, it is as collectable as with nothing to do; the next
        // change tries again.
        internal.kept = engine.keepValueTraced(signal.ctx, .{ .instance = signal }) catch null;
    }
}

/// dom.event_listener_changes: the event listener list of `target`, a dependent
/// signal with a source (`createDependentAbortSignal`), changed.
fn listenersChanged(target: *runtime.Instance) void {
    keepBySources(target, getInternal(target) orelse return);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Nobody can hold a signal to add an algorithm to before one exists.
    abort_algorithms.install(.{ .add = addAlgorithm, .remove = removeAlgorithm, .remove_listed = removeListedAlgorithm, .create_dependent = createDependentAbortSignal, .signal_abort = signalAbortHook });
    event_listener_changes.installStep(&listenersChanged);
}

/// AbortSignal's own construction steps: the generated chain runs
/// EventTarget's first (an AbortSignal is an EventTarget: `abort` is fired at
/// it and heard).
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// A new AbortSignal in `ctx`'s realm.
fn newSignal(ctx: runtime.Context) !*runtime.Instance {
    return AbortSignal.init(ctx.allocator, ctx);
}

/// AbortSignal's own teardown: the generated chain runs EventTarget's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    if (internal.reason == .traced) {
        // A signal freed before script saw it is on its realm's list.
        engine.forgetUnwrappedTracedOwner(instance);
        internal.reason.release();
        internal.reason = .undefined;
    }
    internal.deinit(runtime.allocatorOf(instance));
    Own.remove(instance);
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
    return if (Own.ofState(state)) |internal| internal.aborted else false;
}

/// Getter for reason
///
/// Spec: "return this's abort reason."
pub fn get_reason(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance) orelse return error.InvalidState;
    // The signal keeps its reason; the binding gets a hold of its own.
    return (try engine.retainValue(instance.ctx, internal.reason.value())).take();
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

// The default reasons' messages: DOM leaves them to the implementation. Probed
// 2026-11-22 (lane react1): abort() - Chrome "signal is aborted without reason",
// Firefox "The operation was aborted. ", Safari "The operation was aborted.";
// golden rule 2 with all three differing, mechanism by mechanism (the wording
// Firefox's and Safari's, no trailing space Chrome's and Safari's): Safari's
// string. timeout() - Chrome "signal timed out", Firefox and Safari "The
// operation timed out.": theirs. tests/wpt/crane/react1-abort-reason-messages.html.
const default_abort_message = "The operation was aborted.";
const default_timeout_message = "The operation timed out.";

/// End the pending-activity hold `call_static_timeout` took on `signal`.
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
    const internal = getInternal(signal).?;
    const kept = try reasonOrDefault(signal, if (reason.was_passed) reason.value else runtime.JSValue.jsUndefined, "AbortError", default_abort_message);
    defer kept.release();
    keepReason(signal, internal, kept.value);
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
/// The timer's steps hold the signal, so it lives until they run whatever
/// script holds of it: a signal nobody references still aborts, and its
/// `abort` listeners still hear it. Blink's AbortSignal says the same through
/// HasPendingActivity(); here it is the engine's pending-activity hold,
/// taken with the timer and released when it fires or is cancelled. Without
/// it a collection freed the signal, and the timer found it gone.
pub fn call_static_timeout(instance: *runtime.Instance, milliseconds: u64) anyerror!*runtime.Instance {
    const signal = try newSignal(instance.ctx);
    const internal = getInternal(signal).?;
    const allocator = runtime.allocatorOf(signal);
    // Before the binding wraps it: the hold is taken by the wrapper. Taken
    // before the timer is armed (lane traceerr1): a keep the engine could
    // not record arms no timer, whose fire would release it.
    engine.keepPlatformObjectAliveChecked(signal) catch |err| {
        signal.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(signal));
        return err;
    };
    const task = allocator.create(TimeoutTask) catch |err| {
        releasePendingActivity(signal);
        signal.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(signal));
        return err;
    };
    task.* = .{ .signal = SignalRef.of(signal), .allocator = allocator, .realm = signal.ctx };
    // Step 3, given a Window: an entry of its map of active timers
    // (dom.window_documents.startTimeoutSteps; browser/Context.zig
    // StepTimer) - held while its document is not fully active, as step 4.1
    // says, and cleared with the map when the document unloads or is
    // destroyed ([ruling keepaudit1-7]).
    switch (window_documents.startTimeoutSteps(signal.ctx, milliseconds, &TimeoutTask.window_steps, task)) {
        .started => |key| {
            task.key = key;
            internal.timeout = task;
            return signal;
        },
        // A Window whose document is gone: step 4.1 waits for a document
        // fully active again, which never comes - nothing is armed, and
        // nothing holds the signal for steps that never run (a timeout of
        // 1e9 ms made in a removed frame would hold it that long otherwise).
        .never => {
            allocator.destroy(task);
            releasePendingActivity(signal);
            return signal;
        },
        .elsewhere => {},
    }
    // Given a worker's global (or a realm with no map of its own): the
    // realm's timer, whose clock stands still while the worker is suspended
    // (html/worker_event_loop.zig SuspendClock: step 4.1's "the worker is
    // not suspended"). Owned by the timer (TimeoutTask's comment says who
    // frees it on every path); 0 also when the timer cannot promise the drop,
    // and then the signal never times out, as with no timer at all.
    const timer = signal.ctx.timer orelse {
        allocator.destroy(task);
        releasePendingActivity(signal);
        return signal;
    };
    task.timer = timer;
    task.id = timer.setTimeoutOwned(milliseconds, &TimeoutTask.fire, task, &TimeoutTask.drop);
    if (task.id == 0) {
        allocator.destroy(task);
        releasePendingActivity(signal);
        return signal;
    }
    internal.timeout = task;
    return signal;
}

/// AbortSignal.timeout()'s timer data. Who frees it, on every path:
/// - given a Window, an entry of its map of active timers (`key`;
///   dom.window_documents.TimeoutSteps): `completed` when its task runs,
///   `cleared` when the map is cleared (its document unloads or is destroyed,
///   its window ends: the hold ends then, while the realm stands), `dropped`
///   when its task or timer is dropped (bytes only);
/// - given a worker's global, its realm's timer (`timer`, `id`): `fire` when
///   it fires, `drop` when the timer manager ends with it armed (its event
///   loop is gone; lane tl1, docs/lessons/architecture-a-task-queued-on-a-
///   loop-that-never-runs-again-leaks-its-data.md);
/// - the signal goes first - collected, or its realm ended: `cancel`, from
///   the signal's teardown. A realm ends before its loop's timers do
///   (Browser.deinit ends the page's realms, then the loop; a worker's thread
///   its realm, its agent, then its loop: WorkerThread.main steps c-e), so
///   the signal has normally gone by then and `cancel` took this path first.
const TimeoutTask = struct {
    signal: SignalRef,
    allocator: std.mem.Allocator,
    /// The signal's realm: its Window's map, or its timer.
    realm: runtime.Context,
    /// Given a Window: its map entry's key (0: none).
    key: usize = 0,
    /// Given a worker's global: the realm's timer and its id.
    timer: ?runtime.TimerInterface = null,
    id: runtime.TimerId = 0,

    const window_steps: window_documents.TimeoutSteps = .{ .completed = completed, .cleared = cleared, .dropped = dropped };

    /// The window's map entry completed: its task runs (step 3's "queue a
    /// global task on the timer task source given global"), with its realm's
    /// document fully active.
    fn completed(data: *anyopaque) void {
        fire(data);
    }

    /// The window's map was cleared before the timeout completed - its
    /// document unloaded or was destroyed, its window ended: HTML "run steps
    /// after a timeout" never completes for a document that is not fully
    /// active again, so the signal never aborts, and the timer's hold on it
    /// ends now, while the realm stands (a removed frame's
    /// AbortSignal.timeout(1e9) lived as long as script held the frame's
    /// Window: lane keepaudit1, queue 245). Blink: the delayed task is on the
    /// destroyed context's task runner, which never runs it, and its
    /// ActiveScriptWrappableManager keeps no wrapper of a destroyed context
    /// (ScriptWrappableIsActive).
    fn cleared(data: *anyopaque) void {
        const task: *TimeoutTask = @ptrCast(@alignCast(data));
        defer task.allocator.destroy(task);
        const signal = task.signal.get() orelse return;
        if (getInternal(signal)) |internal| {
            if (internal.timeout == task) internal.timeout = null;
        }
        releasePendingActivity(signal);
    }

    /// The window's map entry was dropped - its task or timer, with its
    /// window gone or its loop ending: `drop`.
    fn dropped(data: *anyopaque) void {
        drop(data);
    }

    fn fire(data: ?*anyopaque) void {
        const task: *TimeoutTask = @ptrCast(@alignCast(data orelse return));
        defer task.allocator.destroy(task);
        const signal = task.signal.get() orelse return;
        const internal = getInternal(signal) orelse return;
        internal.timeout = null;
        // The timer's steps are the signal's last pending activity; they hold
        // it until they have run.
        defer releasePendingActivity(signal);
        // "Queue a global task on the timer task source given global": the
        // steps run as a task of the signal's realm, entered from the event
        // loop - a worker's realm with its own agent, and its task ended the
        // worker's way. A realm that has gone runs nothing.
        engine.runTaskInRealm(signal.ctx, abortTimedOut, signal) catch {};
    }

    /// The task's steps: signal abort given signal and a new "TimeoutError"
    /// DOMException.
    fn abortTimedOut(data: ?*anyopaque) void {
        const signal: *runtime.Instance = @ptrCast(@alignCast(data orelse return));
        const reason = engine.createDOMException(signal.ctx, "TimeoutError", default_timeout_message) catch return;
        defer reason.release();
        signalAbortWith(signal, reason.value);
    }

    /// The steps never run: a timer manager ended with the timer armed, or
    /// the window's entry was dropped. A signal still there is detached - its
    /// later teardown must not `cancel` a task already freed. Frees memory
    /// and nothing else, as every drop does: the pending-activity hold is the
    /// engine's, and no engine call is made from a loop's end (a worker's
    /// agent has ended by then); the hold goes with the signal's wrapper at
    /// its realm's end.
    fn drop(data: ?*anyopaque) void {
        const task: *TimeoutTask = @ptrCast(@alignCast(data orelse return));
        defer task.allocator.destroy(task);
        const signal = task.signal.get() orelse return;
        const internal = getInternal(signal) orelse return;
        if (internal.timeout == task) internal.timeout = null;
    }

    /// The signal is going: its timer must not fire into it, and nothing
    /// holds it for the timer any more. A window's entry that could not be
    /// taken out has handed this to `dropped` already, which freed it.
    fn cancel(self: *TimeoutTask) void {
        if (self.key != 0) {
            if (!window_documents.cancelTimeoutSteps(self.realm, self.key)) return;
        } else if (self.timer) |timer| {
            _ = timer.clearTimeout(self.id);
        }
        if (self.signal.get()) |signal| releasePendingActivity(signal);
        self.allocator.destroy(self);
    }
};

/// Operation: throwIfAborted
///
/// Spec: "If this is aborted, then throw this's abort reason."
pub fn call_throwIfAborted(instance: *runtime.Instance) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    if (!internal.aborted) return;
    try engine.throwValue(instance.ctx, internal.reason.value());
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

/// `reason` held by the signal, or a new `name` DOMException of its realm
/// when it is undefined - an optional `any` argument not given. OWNED.
fn reasonOrDefault(signal: *runtime.Instance, reason: runtime.JSValue, name: []const u8, message: []const u8) !engine.Owned {
    if (!reason.isUndefined()) return engine.retainValue(signal.ctx, reason);
    return engine.createDOMException(signal.ctx, name, message);
}

/// `dom.abort_algorithms.signalAbort`: `signalAbort`, with the error set a
/// function pointer needs.
fn signalAbortHook(signal: *runtime.Instance, reason: runtime.JSValue) anyerror!void {
    return signalAbort(signal, reason);
}

/// DOM § 3.3 "signal abort", given an optional reason (undefined: not
/// given). AbortController.abort() (through dom.abort_algorithms) and the
/// Streams AbortSteps reach it. The reason is borrowed.
pub fn signalAbort(instance: *runtime.Instance, reason: runtime.JSValue) ImplError!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    // Step 1: If signal is aborted, then return.
    if (internal.aborted) return;
    // Step 2: Set signal's abort reason to reason if it is given; otherwise
    // to a new "AbortError" DOMException.
    const owned = reasonOrDefault(instance, reason, "AbortError", default_abort_message) catch return error.OutOfMemory;
    defer owned.release();
    signalAbortWith(instance, owned.value);
}

/// "Signal abort" steps 2-6 with the reason decided. `reason` is borrowed;
/// every signal that takes it takes its own handle.
fn signalAbortWith(signal: *runtime.Instance, reason: runtime.JSValue) void {
    const internal = getInternal(signal) orelse return;
    if (internal.aborted) return;
    // Nobody waits for it: no step below runs script, or does anything that
    // script can tell.
    if (internal.dependent_signals.len == 0 and internal.abort_algorithms.count() == 0 and !isHeard(signal)) return setReason(signal, internal, reason);
    // Held to the end of the steps, which run script: it may let go of the
    // signal, and an aborted one is kept by nothing else.
    const held = runtime.ObjectHold.take(signal) catch null;
    defer if (held) |hold| hold.give();
    setReason(signal, internal, reason);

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
    for (internal.dependent_signals.items()) |ref| {
        const dependent = ref.get() orelse continue;
        const dependent_internal = getInternal(dependent) orelse continue;
        if (dependent_internal.aborted) continue;
        const hold = runtime.ObjectHold.take(dependent) catch null;
        setReason(dependent, dependent_internal, reason);
        const kept = hold orelse continue;
        to_abort.append(allocator, kept) catch kept.give();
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
    return event_listener_types.hasListenersOfType(signal, "abort");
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
    if (!isHeard(signal)) return;
    const event = interfaces.Event.call_constructor(
        signal.ctx,
        runtime.DOMString.initInterned("abort"),
        webidl.Opt(dictionaries.EventInit).notPassed(),
    ) catch return;
    const generation = runtime.SlabAllocator.generationOf(event);
    // "Signal abort" step 5 fires an event: trusted (DOM 2.10).
    _ = @import("dom").fire_event.dispatchTrusted(signal, event) catch {};
    event.releaseIfUnwrapped(generation);
}

/// DOM § 3.3 "create a dependent abort signal" from `signals`, using
/// AbortSignal, in `ctx`'s realm.
pub fn createDependentAbortSignal(ctx: runtime.Context, signals: []const *runtime.Instance) !*runtime.Instance {
    // Step 1: Let resultSignal be a new object implementing signalInterface.
    const result = try newSignal(ctx);
    errdefer runtime.gc.releaseOwned(result);
    const result_internal = getInternal(result).?;
    const allocator = runtime.allocatorOf(result);

    // Step 2: For each signal of signals: if signal is aborted, set
    // resultSignal's abort reason to signal's abort reason and return it.
    for (signals) |signal| {
        const internal = getInternal(signal) orelse continue;
        if (!internal.aborted) continue;
        result_internal.aborted = true;
        keepReason(result, result_internal, internal.reason.value());
        return result;
    }

    // Step 3: Set resultSignal's dependent to true.
    result_internal.dependent = true;

    // Step 4: For each signal of signals:
    for (signals) |signal| {
        const internal = getInternal(signal) orelse continue;
        if (!internal.dependent) {
            // Step 4.1: If signal's dependent is false, append signal to
            // resultSignal's source signals and resultSignal to signal's
            // dependent signals.
            try link(allocator, result_internal, result, internal, signal);
        } else {
            // Step 4.2: Otherwise, for each sourceSignal of signal's source
            // signals, do the same with sourceSignal. (A source is never
            // aborted - it would have aborted signal - nor dependent.)
            for (internal.source_signals.items()) |ref| {
                const source = ref.get() orelse continue;
                const source_internal = getInternal(source) orelse continue;
                try link(allocator, result_internal, result, source_internal, source);
            }
        }
    }
    // (What keeps it asks what listens to it: `keepBySources`.)
    if (result_internal.source_signals.len > 0) try event_listener_changes.watch(result);
    // Step 5: Return resultSignal.
    return result;
}

/// Append `source` to `result`'s source signals and `result` to `source`'s
/// dependent signals - sets, so each at most once.
fn link(allocator: std.mem.Allocator, result_internal: *InternalState, result: *runtime.Instance, source_internal: *InternalState, source: *runtime.Instance) !void {
    for (result_internal.source_signals.items()) |ref| {
        if (ref.get() == source) return;
    }
    try result_internal.source_signals.append(allocator, SignalRef.of(source));
    try appendDependent(allocator, source_internal, SignalRef.of(result));
}

/// Append `dependent` to a source's dependent signals, a weak set: a controller
/// the page keeps is followed by a signal for each request of its life. Before
/// the list grows it lets go of those that have gone, and grows only when more
/// than half of it stays.
fn appendDependent(allocator: std.mem.Allocator, source: *InternalState, dependent: SignalRef) !void {
    const list = &source.dependent_signals;
    const capacity = @max(list.block_capacity, 1);
    if (list.len == capacity) {
        const items = list.items();
        var live: u32 = 0;
        for (items) |ref| {
            if (ref.get() == null) continue;
            items[live] = ref;
            live += 1;
        }
        list.len = live;
        if (live * 2 > capacity) try list.ensureUnusedCapacity(allocator, live);
    }
    list.appendAssumeCapacity(dependent);
}
