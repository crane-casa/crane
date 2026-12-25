//! Implementation for AbortController interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-abortcontroller
//!
//! AbortController provides a way to abort one or more web requests.
//! When abort() is called, the controller's signal is aborted.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const AbortController = interfaces.AbortController;
const dom = @import("dom");
const abort_algorithms = dom.abort_algorithms;

pub const State = AbortController.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// The one place that a controller's wrapper has for an edge (`traced_fields`): its signal's, or a reason's that came before it.
const signal_place = 0;
const signal_slot: engine.TracedSlot = .{ .name = "signal", .same_object = true, .field = signal_place };

/// Internal state for AbortController
///
/// Spec: https://dom.spec.whatwg.org/#abortcontroller
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    /// Every controller's wrapper has a place for its signal's edge
    /// (runtime.lifetime.tracedFieldsOf).
    pub const traced_fields: u8 = 1;

    /// The controller's signal, once anybody asked for it (`signalOf`).
    signal: ?*runtime.Instance = null,

    /// The controller's wrapper keeps the signal's, once the signal has been
    /// handed out (`signal_slot`: an edge, not a root) - Blink traces
    /// `signal_` from the controller. In a place of the wrapper's own, and with
    /// no edge back: a signal asks nothing of its controller, which goes when
    /// script lets go of it, as in the browsers.
    keeps_signal: bool = false,

    /// The first read of the signal by a page put it into the place of the
    /// controller's wrapper (`first_signal`). An edge that is drawn elsewhere
    /// may be a property of the wrapper's instead (a Browser that has an
    /// isolated world), and the place has what it had: nothing, or the reason
    /// of an abort() that came first.
    signal_in_place: bool = false,

    /// A page's abort() came before anybody asked for the signal
    /// (`direct_abort`), which has not been told of it: there is none yet, or
    /// the one read that makes it is under way (`first_signal`). Until then the
    /// controller's wrapper keeps the reason, in the place that will be the
    /// signal's.
    aborted: bool = false,

    /// The generation of the signal as this controller made it. A context's
    /// teardown sweep frees cached objects in no particular order: the signal
    /// can go before its controller.
    signal_generation: u64 = 0,

    /// runtime.VTable.ends_plainly: there is no signal, or script was handed it - it has a wrapper then, which ends it, and
    /// the edge to that went with the controller's own, as a reason did that the wrapper kept.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "signal", "keeps_signal", "signal_in_place", "aborted", "signal_generation" });
        }
        const self: *const InternalState = &state._embedded;
        return self.signal == null or self.keeps_signal;
    }

    /// `controller`: the object this state is, whose edge goes - from its
    /// teardown, the collector's too. Touches the signal only when nothing
    /// else owns it.
    fn releaseSignal(self: *InternalState, controller: *runtime.Instance) void {
        const signal = self.signal orelse return;
        self.signal = null;
        const wrapped = self.keeps_signal;
        if (wrapped) engine.forgetTracedChild(controller, signal_slot);
        self.keeps_signal = false;
        // The edge is drawn from wrapper to wrapper: the signal had one, so the
        // wrapper cache owns it, and frees it when that wrapper goes - in this
        // collection too, where its own teardown is still to run (`endsPlainly`
        // leaves it to that as well).
        if (wrapped) return;
        // Freed already, by its realm's end, and its slot may hold something
        // else by now.
        if (runtime.SlabAllocator.generationOf(signal) != self.signal_generation) return;
        // Wrapped, though no edge could be drawn for want of memory: the
        // wrapper cache's too. (A signal script holds outlives its controller:
        // `const s = new AbortController().signal`.)
        if (engine.hasWrapper(signal)) return;
        // Only this controller ever pointed at it: it was aborted before
        // anybody read it (`get_signal`, its one exit, wraps it). So this
        // controller frees it WHOLE: its teardown chain and its storage - its
        // slab slot and state block (runtime.Instance.deinit). WebKit's
        // controller holds a Ref<AbortSignal> and Blink's traces signal_:
        // either reference is a full owning one.
        //
        // This used to run only the interface's destructor chain
        // (`interfaces.AbortSignal.deinit`), which releases the state
        // and never the slot - and nothing else would ever return it.
        // testharness.js makes a controller per test and never reads its
        // signal, so a WPT runner process kept one torn-down signal per
        // subtest until its Browser ended: 14,463 after ten dom/ files
        // (lane abortsig1).
        runtime.Instance.deinit(signal);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    dom.controller_signals.install(.{ .give = giveSignal, .of = signalIfMade });
}

/// `dom.controller_signals.give`: an heir's constructor made this's signal.
fn giveSignal(controller: *runtime.Instance, signal: *runtime.Instance) anyerror!void {
    const internal = Own.get(controller) orelse return error.InvalidState;
    if (internal.signal != null or internal.aborted) return error.InvalidState;
    internal.signal = signal;
    internal.signal_generation = runtime.SlabAllocator.generationOf(signal);
}

fn signalIfMade(controller: *runtime.Instance) ?*runtime.Instance {
    const internal = Own.get(controller) orelse return null;
    const signal = internal.signal orelse return null;
    return if (runtime.SlabAllocator.generationOf(signal) == internal.signal_generation) signal else null;
}

/// Construction (the generated chain made the object): a controller whose signal nobody has asked for.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    // What the bytes of a new State are.
    if (comptime !runtime.newIsZeroed(InternalState, &.{})) @compileError("a new AbortController's state is not zeros any more: write what differs");
    _ = Own.createFor(StateType, instance);
}

/// AbortController's own teardown: the signal nobody was handed.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.releaseSignal(instance);
    Own.remove(instance);
}

/// Constructor implementation
///
/// Spec: § 3.2.1 "The AbortController() constructor steps are:"
/// 1. Let signal be a new AbortSignal object
/// 2. Set this's signal to signal
///
/// The object is made when it is first asked for (`signalOf`), which nobody can tell: a signal does nothing until it is
/// aborted, listened to or handed on, and all of that begins with `signal` or with abort(). A page that makes a controller for
/// each request it may cancel, and testharness.js with one a test, ask for few of them. (The browsers make it here.)
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// This's signal, made now if nobody asked before (the constructor's two steps) - and aborted, if a page's abort() came first.
fn signalOf(instance: *runtime.Instance, internal: *InternalState) !*runtime.Instance {
    const signal = try madeSignal(instance, internal);
    if (internal.aborted) {
        // Out of its place before the signal's wrapper takes that.
        const reason = engine.valueInPlace(instance, signal_place) orelse return error.InvalidState;
        defer reason.release();
        try abort_algorithms.signalAbort(signal, reason.value, .unasked);
        internal.aborted = false;
    }
    return signal;
}

/// This's signal, made now if nobody asked before, which may have an abort() still to be told of (`aborted`).
fn madeSignal(instance: *runtime.Instance, internal: *InternalState) !*runtime.Instance {
    if (internal.signal) |signal| return signal;
    const signal = try interfaces.AbortSignal.init(instance.ctx.allocator, instance.ctx);
    internal.signal = signal;
    internal.signal_generation = runtime.SlabAllocator.generationOf(signal);
    return signal;
}

/// The signal the controller keeps and script has been handed: the binding answers a read with it (codegen writer.zig,
/// `impl_kept_same_object`).
pub inline fn kept_signal(state: *const State) ?*runtime.Instance {
    const internal = &state._embedded;
    if (!internal.keeps_signal) return null;
    const signal = internal.signal orelse return null;
    return if (dom.same_object_cache.liveChild(signal, internal.signal_generation)) signal else null;
}

/// The first read of `signal`, which the binding answers with no call of the getter: it ties the two wrappers between these halves
/// (engines/v8 direct_members.zig `answerFirst`; lane bind621, GitHub #950).
pub const first_signal = struct {
    pub const owner_field = signal_place;
    pub const object_field: ?u8 = null;
    pub const how: dom.same_object_cache.Made = .impl_keeps;
    /// Where the signal's wrapper takes over what the controller's had in that field before it, when there was something.
    pub const passed_on = abort_algorithms.reason_place;

    /// Whether the controller's wrapper has the signal's in that field, where every later read finds it. By way of the signal and the
    /// record of its wrapper a read in a loop took 179 instructions, and Chrome's 161 (GitHub #928).
    pub inline fn inOwner(state: *const State) bool {
        return state._embedded.signal_in_place;
    }

    pub inline fn make(instance: *runtime.Instance) anyerror!*runtime.Instance {
        return madeSignal(instance, Own.get(instance) orelse return error.InvalidState);
    }

    /// The reason of an abort() that came before the signal.
    pub inline fn hasSomethingOf(instance: *runtime.Instance) bool {
        return instance.getState(State)._embedded.aborted;
    }

    pub inline fn name(instance: *runtime.Instance, signal: *runtime.Instance) void {
        const internal = &instance.getState(State)._embedded;
        internal.keeps_signal = true;
        internal.signal_in_place = true;
        if (!internal.aborted) return;
        internal.aborted = false;
        abort_algorithms.signalAbortInPlace(signal);
    }
};

/// Getter for signal
///
/// Spec: § 3.2.2 "The signal getter steps are to return this's signal"
pub fn get_signal(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = Own.get(instance) orelse return error.InvalidState;
    const signal = try signalOf(instance, internal);
    // [SameObject], and the signal carries `onabort` and its listeners: keep
    // its wrapper for as long as this controller's (once).
    if (!internal.keeps_signal) {
        try engine.traceChildChecked(instance, signal, signal_slot);
        // In a realm that wraps nothing any more there is no edge, and no wrapper that would end the signal: it stays this
        // controller's (`releaseSignal`).
        internal.keeps_signal = engine.hasWrapper(signal);
    }
    return signal;
}

/// Operation: abort
///
/// Spec: § 3.2.3 "The abort(reason) method steps are to signal abort on this's signal with reason"
pub fn call_abort(instance: *runtime.Instance, reason: webidl.Opt(runtime.JSValue)) anyerror!void {
    const internal = Own.get(instance) orelse return error.InvalidState;

    // Signal abort on the associated signal: AbortSignal's step, through
    // dom.abort_algorithms. Per DOM spec, reason is typed as `any` which maps
    // to runtime.JSValue
    const reason_value: runtime.JSValue = if (reason.was_passed)
        reason.value
    else
        runtime.JSValue.jsUndefined;
    // (A page's abort() of a signal that nobody asked for: `direct_abort`.)
    if (internal.aborted) return;
    const signal = try signalOf(instance, internal);
    // An object may reach this controller. The signal's wrapper names the
    // reason to the collector; for a signal that script has not read the
    // engine holds it, whatever it reaches (AbortSignal's `reason`). So the
    // signal is given out first, as a read of it would.
    if ((reason_value == .handle or reason_value == .instance) and !engine.hasWrapper(signal)) _ = try get_signal(instance);
    abort_algorithms.signalAbort(signal, reason_value, .unasked) catch return error.InvalidState;
}

/// `abort(reason)` of a page's script (codegen direct_members.zig): `controller` is the call's receiver, whose wrapper is in the
/// calling frame to its end, `reason` what the call was given, in that frame too, and `script` the bracket that the generic callback
/// runs in, for what may run script. `error.AskGeneric` with nothing done.
///
/// Of a signal that nobody asked for nobody can tell that it is not there: the controller keeps the reason itself, by an edge of its
/// wrapper's, and `signalOf` does the rest when it is asked. `new AbortController().abort(1)` made a signal, listed it with its
/// realm's objects that have no wrapper, and ended it with the controller, 4,000 of its 6,600 instructions (GitHub #927). (The browsers
/// make the signal with the controller.)
pub inline fn direct_abort(controller: dom.ToWrite(State), reason: anytype, script: anytype) error{AskGeneric}!void {
    const internal = &controller.state._embedded;
    const signal = internal.signal orelse {
        // "Signal abort" step 1: If signal is aborted, then return.
        if (internal.aborted) return;
        // Step 2, of a signal with no algorithm, no dependent signal and no listener.
        if (reason.isGiven()) {
            reason.keepIn(signal_place);
        } else {
            const exception = engine.newDOMException(controller.instance.ctx, "AbortError", abort_algorithms.default_message) catch return error.AskGeneric;
            reason.keepObjectIn(signal_place, exception);
        }
        internal.aborted = true;
        return;
    };
    // One that script was never handed is what a native algorithm asked for (`Navigation`), and nothing keeps it for this call.
    if (!internal.keeps_signal) return error.AskGeneric;
    const bracket = script.enter();
    defer script.leave(bracket);
    var lent: usize = undefined;
    abort_algorithms.signalAbort(signal, reason.value(&lent), .by_caller) catch return error.AskGeneric;
}
