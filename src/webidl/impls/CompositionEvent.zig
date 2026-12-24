//! Implementation for CompositionEvent interface
//!
//! Spec: https://w3c.github.io/uievents/#interface-compositionevent
//!
//! ```idl
//! [Exposed=Window]
//! interface CompositionEvent : UIEvent {
//!   constructor(DOMString type, optional CompositionEventInit eventInitDict = {});
//!   readonly attribute USVString data;
//! };
//! dictionary CompositionEventInit : UIEventInit {
//!   DOMString data = "";
//! };
//! partial interface CompositionEvent {  // legacy
//!   undefined initCompositionEvent(DOMString typeArg, optional boolean bubblesArg = false,
//!       optional boolean cancelableArg = false, optional WindowProxy? viewArg = null,
//!       optional DOMString dataArg = "");
//! };
//! ```

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const event_construction = dom.event_construction;
const CompositionEvent = interfaces.CompositionEvent;

pub const State = CompositionEvent.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    data: dom.KeptText = .{},

    /// runtime.VTable.ends_plainly: a short text is here.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{"data"});
        }
        return state._embedded.data.isInPlace();
    }
};

const Own = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// Construction: the UIEvent part is made (the generated chain); CompositionEvent's own state.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// Its text, where it is longer than the object has room for; the UIEvent part's end follows.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.data.deinit(instance.ctx.allocator);
    Own.remove(instance);
}

/// Constructor: inner event creation steps, UIEventInit's members, then data.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.CompositionEventInit)) !void {
    const dict = event_construction.optionsOf(&eventInitDict);
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(&dict.base.base));
    event_construction.initializeUIEvent(instance, event_construction.uiEventInitFrom(&dict.base));
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (dict.data) |data| try internal.data.set(instance.ctx.allocator, data.asSlice());
}

/// `new CompositionEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const dom.CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(CompositionEvent, realm, event_type);
}

/// data: what the event was initialized to. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_data(state: *const State) []const u8 {
    return if (Own.ofState(state)) |internal| internal.data.slice() else "";
}

/// Operation: initCompositionEvent (legacy)
/// Spec: https://w3c.github.io/uievents/#dom-compositionevent-initcompositionevent
///
/// "If this's dispatch flag is set, return; initialize this with typeArg,
/// bubblesArg and cancelableArg; set view to viewArg and data to dataArg."
pub fn call_initCompositionEvent(instance: *runtime.Instance, typeArg: runtime.DOMString, bubblesArg: webidl.Opt(bool), cancelableArg: webidl.Opt(bool), viewArg: webidl.Opt(?typedefs.WindowProxy), dataArg: webidl.Opt(runtime.DOMString)) anyerror!void {
    if (event_construction.dispatchFlag(instance)) return;
    try interfaces.UIEvent.call_initUIEvent(instance, typeArg, bubblesArg, cancelableArg, if (viewArg.was_passed) webidl.Opt(?*runtime.Instance).passed(viewArg.value) else webidl.Opt(?*runtime.Instance).notPassed(), webidl.Opt(i32).notPassed());
    const internal = getInternal(instance) orelse return;
    try internal.data.set(instance.ctx.allocator, if (dataArg.was_passed) dataArg.value.asSlice() else "");
}
