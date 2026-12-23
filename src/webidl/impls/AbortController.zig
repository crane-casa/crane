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
const same_object = @import("dom").same_object;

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
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    /// Every controller's wrapper has a place for its signal's edge
    /// (runtime.lifetime.tracedFieldsOf).
    pub const traced_fields: u8 = 1;

    /// The controller's signal, once script or abort() asked for it (`signalOf`).
    signal: ?*runtime.Instance = null,

    /// The controller's wrapper keeps the signal's once the signal has been
    /// handed out (an edge, not a root: same_object.Traced) - Blink traces
    /// `signal_` from the controller. In a place of the wrapper's own, and with
    /// no edge back: a signal asks nothing of its controller, which goes when
    /// script lets go of it, as in the browsers.
    signal_edge: same_object.Traced = .{ .slot = .{ .name = "signal", .same_object = true, .field = 0 } },

    /// The generation of the signal as this controller made it. A context's
    /// teardown sweep frees cached objects in no particular order: the signal
    /// can go before its controller.
    signal_generation: u64 = 0,

    /// runtime.VTable.ends_plainly: there is no signal, or script was handed it - it has a wrapper then, which ends it, and
    /// the edge to that went with the controller's own.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "signal", "signal_edge", "signal_generation" });
        }
        const self: *const InternalState = &state._embedded;
        return self.signal == null or self.signal_edge.drawn;
    }

    /// `controller`: the object this state is, whose edge goes - from its
    /// teardown, the collector's too. Touches the signal only when nothing
    /// else owns it.
    fn releaseSignal(self: *InternalState, controller: *runtime.Instance) void {
        const signal = self.signal orelse return;
        self.signal = null;
        const wrapped = self.signal_edge.drawn;
        self.signal_edge.release(controller);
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

/// Construction (the generated chain made the object): a controller whose signal nobody has asked for.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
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

/// This's signal, made now if nobody asked before (the constructor's two steps).
fn signalOf(instance: *runtime.Instance, internal: *InternalState) !*runtime.Instance {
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
    if (!internal.signal_edge.drawn) return null;
    const signal = internal.signal orelse return null;
    return if (@import("dom").same_object_cache.liveChild(signal, internal.signal_generation)) signal else null;
}

/// The first read of `signal`, which the binding answers with no call of the getter: it ties the two wrappers between these halves
/// (engines/v8 direct_members.zig `answerFirst`; lane bind621, GitHub #950).
pub const first_signal = struct {
    pub const owner_field = 0;
    pub const object_field: ?u8 = null;
    pub const how: @import("dom").same_object_cache.Made = .impl_keeps;

    pub inline fn make(instance: *runtime.Instance) anyerror!*runtime.Instance {
        return signalOf(instance, Own.get(instance) orelse return error.InvalidState);
    }

    pub inline fn name(instance: *runtime.Instance, _: *runtime.Instance) void {
        instance.getState(State)._embedded.signal_edge.drawn = true;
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
    if (!internal.signal_edge.drawn) {
        try internal.signal_edge.hold(instance, signal);
        // In a realm that wraps nothing any more there is no edge, and no wrapper that would end the signal: it stays this
        // controller's (`releaseSignal`).
        internal.signal_edge.drawn = engine.hasWrapper(signal);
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
    const signal = try signalOf(instance, internal);
    // An object may reach this controller. The signal's wrapper names the
    // reason to the collector; for a signal that script has not read the
    // engine holds it, whatever it reaches (AbortSignal's `reason`). So the
    // signal is given out first, as a read of it would.
    if ((reason_value == .handle or reason_value == .instance) and !engine.hasWrapper(signal)) _ = try get_signal(instance);
    @import("dom").abort_algorithms.signalAbort(signal, reason_value) catch |err| {
        return switch (err) {
            error.InvalidState => error.InvalidState,
            else => error.InvalidState,
        };
    };
}
