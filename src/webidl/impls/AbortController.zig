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

pub const State = AbortController.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// Internal state for AbortController
///
/// Spec: https://dom.spec.whatwg.org/#abortcontroller
pub const InternalState = struct {
    /// In the controller's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    /// Its wrapper's place for its signal's, which has one for it (codegen
    /// same_object_children.zig, `in_fields`): once the signal has been handed
    /// out each keeps the other - Blink traces `signal_` from the controller.
    pub const traced_fields: u8 = 1;

    /// The controller's "signal", from the first time that anything asks for it
    /// (`signalOf`): nobody can tell a signal that nobody has seen from one that
    /// is not made yet, and many a controller is made whose signal nothing
    /// reads - testharness.js makes one for each test. OWNED until the generated
    /// getter has handed it out (`isHandedOut`).
    signal: ?*runtime.Instance = null,

    /// runtime.VTable.ends_plainly: it has no signal, or one that ends with its
    /// own wrapper.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{ "cached_signal", "cached_signal_generation" });
            runtime.endKnowsFields(InternalState, &.{"signal"});
        }
        return state._embedded.signal == null or isHandedOut(state);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// Whether the generated getter has handed the signal out. It has a wrapper
/// from then on, which the signal ends with - it may be long after this
/// controller: `const s = new AbortController().signal`.
///
/// The controller once ended its signal unconditionally, on the premise that
/// one made by its init is never wrapped. Every `controller.signal` had
/// wrapped it: a collected controller freed a signal that script still held,
/// and a collected signal left the controller a pointer into the slab.
fn isHandedOut(state: anytype) bool {
    return state.own.cached_signal != null;
}

/// This controller's signal, made now when nothing has asked for it before, in
/// the controller's realm as DOM 3.2.1's constructor steps say.
fn signalOf(instance: *runtime.Instance) !*runtime.Instance {
    const internal = Own.get(instance) orelse return error.InvalidState;
    const signal = internal.signal orelse {
        internal.signal = try interfaces.AbortSignal.init(runtime.allocatorOf(instance), instance.ctx);
        return internal.signal.?;
    };
    // A realm's end takes the wrappers it has, and their objects, in no order: its signal may be gone before it.
    const state = instance.getState(State);
    if (isHandedOut(state) and runtime.SlabAllocator.generationOf(signal) != state.own.cached_signal_generation) return error.InvalidState;
    return signal;
}

/// AbortController's own construction steps: the generated chain made the
/// object.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// AbortController's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    // A signal that nothing was handed goes WHOLE: its teardown chain and its
    // storage - its slab slot and state block (runtime.Instance.deinit).
    // WebKit's controller holds a Ref<AbortSignal> and Blink's traces signal_:
    // either reference is a full owning one. This used to run only the
    // interface's destructor chain, which releases the state and never the
    // slot, so a WPT runner process kept one torn-down signal per subtest until
    // its Browser ended: 14,463 after ten dom/ files (lane abortsig1).
    //
    // One that has a wrapper though no getter handed it out is that wrapper's.
    if (internal.signal) |signal| if (!isHandedOut(instance.getState(State)) and !engine.hasWrapper(signal)) runtime.Instance.deinit(signal);
    Own.remove(instance);
}

/// Constructor implementation
///
/// Spec: § 3.2.1 "The AbortController() constructor steps are:"
/// 1. Let signal be a new AbortSignal object
/// 2. Set this's signal to signal
///
/// Both when something asks for the signal (`InternalState.signal`).
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// Getter for signal
///
/// Spec: § 3.2.2 "The signal getter steps are to return this's signal"
pub fn get_signal(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // [SameObject], and the signal carries `onabort` and its listeners: the
    // generated getter keeps its wrapper for as long as this controller's.
    return signalOf(instance);
}

/// Operation: abort
///
/// Spec: § 3.2.3 "The abort(reason) method steps are to signal abort on this's signal with reason"
pub fn call_abort(instance: *runtime.Instance, reason: webidl.Opt(runtime.JSValue)) anyerror!void {
    const signal = try signalOf(instance);

    // Signal abort on the associated signal: AbortSignal's step, through
    // dom.abort_algorithms. Per DOM spec, reason is typed as `any` which maps
    // to runtime.JSValue
    const reason_value: runtime.JSValue = if (reason.was_passed)
        reason.value
    else
        runtime.JSValue.jsUndefined;
    @import("dom").abort_algorithms.signalAbort(signal, reason_value) catch |err| {
        return switch (err) {
            error.InvalidState => error.InvalidState,
            else => error.InvalidState,
        };
    };
}
