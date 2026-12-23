//! Implementation for CustomEvent interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-customevent
//! WHATWG DOM Standard §2.4
//!
//! CustomEvent extends Event and adds a detail property for custom data.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const CustomEvent = interfaces.CustomEvent;
const Event = interfaces.Event;
/// CustomEvent is an Event: its ancestor's state is reached through Event's
/// impl (AGENTS.md "The impls boundary", rule 1).
pub const State = CustomEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// What a CustomEvent adds to an Event, kept by value in its State
/// (runtime.OwnState): the detail attribute's value.
///
/// A primitive is the value itself. Anything else is a traced hold, no root:
/// the event's wrapper - in any world - keeps it, and until the event has one
/// its realm's list of unwrapped owners does (engine.keepValueTracedFor), so
/// a detail that closes over its event is collected with it. The event keeps
/// a value of its own: the one the constructor receives belongs to the
/// argument conversion. All three browsers keep it as one field of the event:
/// Blink CustomEvent::detail_ (a TraceWrapperV8Reference; empty reads null),
/// WebKit m_detail (a JSValueInWrappedObject), Gecko mDetail (a JS::Value
/// traced with the event).
pub const InternalState = struct {
    pub const embedded_in_state = true;

    detail: engine.TracedValueHold = .null,

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the collector
    /// keeps the detail while the event is reached.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        if (Own.get(instance)) |internal| internal.detail.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: whatever the detail is, its event's end
    /// has no more to do for it than `letGo`.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{"detail"});
        }
        return true;
    }

    /// The hold of a detail that is no primitive: a cell of its agent's that
    /// nothing else names. (The event was wrapped, so it is on no list of
    /// owners without a wrapper.)
    pub fn letGo(state: anytype) void {
        state._embedded.detail.release();
        state._embedded.detail = .null;
    }
};

const Own = runtime.OwnState(State, InternalState);

/// Set `event`'s detail attribute to `value` (borrowed), letting the one it
/// had go. A platform object is kept as its wrapper in its relevant realm.
/// Fails, changing nothing, when it could not be kept (lane traceerr1).
fn setDetail(event: *runtime.Instance, value: runtime.JSValue) engine.Error!void {
    const internal = Own.get(event) orelse return;
    const kept = try engine.keepValueTracedFor(event, event.ctx, value);
    const replaced = internal.detail;
    internal.detail = kept;
    if (replaced != .traced) return;
    replaced.release();
    if (kept != .traced) engine.forgetUnwrappedTracedOwner(event);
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
    const internal = try Own.create(instance);
    internal.* = .{};
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| {
        if (internal.detail == .traced) {
            // An event freed before script saw it is on its realm's list.
            engine.forgetUnwrappedTracedOwner(instance);
            internal.detail.release();
        }
        Own.remove(instance);
    }

    // Call parent Event deinit to clean up base class resources (including state.base.own.type)
    interfaces.Event.deinit(instance);
}

/// Constructor implementation
/// Spec: https://dom.spec.whatwg.org/#dom-customevent-customevent
///
/// The CustomEvent(type, eventInitDict) constructor steps are:
/// 1. Run the Event constructor steps (inherited)
/// 2. Set this's detail attribute to eventInitDict["detail"]
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.CustomEventInit)) !void {
    // DOM "inner event creation steps", with the dictionary's EventInit part, and the type: Event's own, which keeps a short
    // type in the event (it was a block of its own here, and a dead event had it to free).
    const base_init = if (eventInitDict.wasPassed()) eventInitDict.value.base else dictionaries.EventInit{};
    try event_construction.innerEventCreationSteps(instance, @"type", .{
        .bubbles = base_init.bubbles orelse false,
        .cancelable = base_init.cancelable orelse false,
        .composed = base_init.composed orelse false,
    });
    // Step 5, this interface's event constructing steps: `any detail = null`, the dictionary member's default.
    const detail_value = if (eventInitDict.was_passed and eventInitDict.value.detail != null)
        eventInitDict.value.detail.?
    else
        runtime.JSValue.jsNull;
    try setDetail(instance, detail_value);
}

/// `new CustomEvent(type)` and `new CustomEvent(type, init)`, answered from the
/// call's own words as `new Event(type)` is (Event's `direct_constructor`). A
/// type longer than the event has room for is `call_constructor`'s.
pub inline fn direct_constructor(realm: runtime.Context, event_type: *const @import("dom").CallText, init_dict: ?*const dictionaries.CustomEventInit) error{AskGeneric}!*runtime.Instance {
    if (event_type.len > @import("dom").event_dispatch.inline_type_capacity) return error.AskGeneric;
    const instance = @call(.always_inline, CustomEvent.init, .{ realm.allocator, realm }) catch return error.AskGeneric;
    event_construction.startPlainly(Event.State, State, realm, instance, event_type, if (init_dict) |given| event_construction.eventInitFrom(given.base) else null);
    if (init_dict) |given| if (given.detail) |detail| setDetail(instance, detail) catch {
        runtime.gc.releaseFailedConstruction(instance);
        return error.AskGeneric;
    };
    return instance;
}

/// Getter for detail
/// Spec: https://dom.spec.whatwg.org/#dom-customevent-detail
/// Returns the value it was initialized with.
pub fn get_detail(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = Own.get(instance) orelse return runtime.JSValue.jsNull;
    // The event keeps its detail; the binding gets a hold of its own.
    return (try engine.retainValue(instance.ctx, internal.detail.value())).take();
}

/// `event.detail`: the event's own hold of it.
pub fn direct_detail(state: *const State) error{AskGeneric}!runtime.JSValue {
    return (Own.ofState(state) orelse return error.AskGeneric).detail.value();
}

/// Operation: initCustomEvent (legacy)
/// Spec: https://dom.spec.whatwg.org/#dom-customevent-initcustomevent
///
/// The initCustomEvent(type, bubbles, cancelable, detail) method steps are:
/// 1. If this's dispatch flag is set, then return.
/// 2. Initialize this with type, bubbles, and cancelable.
/// 3. Set this's detail attribute to detail.
pub fn call_initCustomEvent(instance: *runtime.Instance, @"type": runtime.DOMString, bubbles: webidl.Opt(bool), cancelable: webidl.Opt(bool), detail: webidl.Opt(runtime.JSValue)) anyerror!void {
    // Step 1: If this's dispatch flag is set, then return.
    if (event_construction.dispatchFlag(instance)) return;

    // Step 2: Initialize this with type, bubbles, and cancelable - Event's
    // own initEvent steps (their step 1 is this one, and holds).
    try interfaces.Event.call_initEvent(instance, @"type", bubbles, cancelable);

    // Step 3: Set this's detail attribute to detail (`optional any detail =
    // null`).
    try setDetail(instance, if (detail.was_passed) detail.value else runtime.JSValue.jsNull);
}
