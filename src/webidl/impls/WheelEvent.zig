//! Implementation for WheelEvent interface
//!
//! Spec: https://w3c.github.io/uievents/#interface-wheelevent
//! WheelEvent inherits from MouseEvent which inherits from UIEvent which inherits from Event

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const WheelEvent = interfaces.WheelEvent;

pub const State = WheelEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// WheelEvent keeps nothing but its four attributes, which its State has.
pub const InternalState = struct {
    /// Nothing to end (runtime.VTable.ends_plainly).
    pub const endsPlainly = runtime.HoldsNothing(&.{}).endsPlainly;
};

/// Constructor implementation
/// Spec: https://w3c.github.io/uievents/#dom-wheelevent-wheelevent
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.WheelEventInit)) !void {
    // Its state: the UIEvent, MouseEvent and own attributes are set below
    const state = instance.getState(State);

    // WheelEventInit inherits MouseEventInit, EventModifierInit, UIEventInit and EventInit.
    const event_init = event_construction.optionsOf(&eventInitDict);
    const mouse_init = &event_init.base;
    const modifier_init = &mouse_init.base;
    const ui_init = &modifier_init.base;
    const base_init = &ui_init.base;

    // DOM "inner event creation steps" and the constructor's step 2 - Event's
    // part: its internal state, the initialized flag, the timeStamp,
    // EventInit's members and the type - through Event's own steps
    // (dom.event_construction), never its state's type.
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(base_init));

    // UIEventInit's members, through UIEvent's own steps
    // (dom.event_construction): it keeps another realm's view as its
    // WindowProxy, which a write into its state would not.
    event_construction.initializeUIEvent(instance, event_construction.mouseUIEventInitFrom(ui_init, mouse_init.button orelse 0));

    // Initialize MouseEvent attributes (in state.base.own)
    event_construction.setMouseCoordinates(&state.base.own, mouse_init, .whole);
    state.base.own.ctrlKey = modifier_init.ctrlKey orelse false;
    state.base.own.shiftKey = modifier_init.shiftKey orelse false;
    state.base.own.altKey = modifier_init.altKey orelse false;
    state.base.own.metaKey = modifier_init.metaKey orelse false;
    state.base.own.button = mouse_init.button orelse 0;
    state.base.own.buttons = mouse_init.buttons orelse 0;
    // MouseEvent keeps it (dom.event_construction): an edge from this event.
    try event_construction.setMouseRelatedTarget(instance, mouse_init.relatedTarget orelse null);
    // The rest of the modifier state, for getModifierState() (UI Events
    // 3.5.3), kept by MouseEvent as its own constructor keeps it.
    try event_construction.setMouseModifierState(instance, @import("dom").modifier_state.fromInit(modifier_init));

    // Initialize WheelEvent-specific attributes (in state.own)
    state.own.deltaX = event_init.deltaX orelse 0.0;
    state.own.deltaY = event_init.deltaY orelse 0.0;
    state.own.deltaZ = event_init.deltaZ orelse 0.0;
    state.own.deltaMode = event_init.deltaMode orelse 0;
}

/// `new WheelEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const @import("dom").CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(WheelEvent, realm, event_type);
}

/// Getter for wheelDeltaX (specs/supplementary/wheel-delta.idl).
pub fn get_wheelDeltaX(instance: *runtime.Instance) anyerror!i32 {
    return wheelDelta(instance, instance.getState(State).own.deltaX);
}

/// Getter for wheelDeltaY.
pub fn get_wheelDeltaY(instance: *runtime.Instance) anyerror!i32 {
    return wheelDelta(instance, instance.getState(State).own.deltaY);
}

/// Getter for wheelDelta: the turn down the page, or across it where there is
/// none down.
pub fn get_wheelDelta(instance: *runtime.Instance) anyerror!i32 {
    const down = try get_wheelDeltaY(instance);
    return if (down != 0) down else get_wheelDeltaX(instance);
}

/// `delta` as `mousewheel` counted it: the other way round, and three for each
/// pixel of the user's own turn, where a notch of a wheel, 40 pixels then, was
/// 120 (Gecko's kTrustedDeltaToWheelDelta in dom/events/WheelEvent.cpp, WebKit's
/// WheelEvent, and Chrome's of a trackpad). Of an event that a page made it is
/// what the page said.
fn wheelDelta(instance: *runtime.Instance, delta: f64) i32 {
    const pixel: f64 = if (interfaces.Event.get_isTrusted(instance) catch false) 3 else 1;
    return std.math.lossyCast(i32, -@round(delta * pixel));
}

/// Getter for momentum
pub fn get_momentum(instance: *runtime.Instance) anyerror!bool {
    _ = instance;
    return error.NotImplemented;
}
