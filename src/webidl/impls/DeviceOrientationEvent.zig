//! Implementation for DeviceOrientationEvent interface
//!
//! https://w3c.github.io/deviceorientation/#device-orientation-event-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const DeviceOrientationEvent = @import("interfaces").DeviceOrientationEvent;

pub const State = DeviceOrientationEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(DeviceOrientationEvent, dictionaries.DeviceOrientationEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.DeviceOrientationEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_alpha(instance: *runtime.Instance) anyerror!?f64 {
    return InternalState.get(instance, .alpha);
}

pub fn get_beta(instance: *runtime.Instance) anyerror!?f64 {
    return InternalState.get(instance, .beta);
}

pub fn get_gamma(instance: *runtime.Instance) anyerror!?f64 {
    return InternalState.get(instance, .gamma);
}

pub fn get_absolute(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .absolute);
}

/// Static operation: requestPermission
pub fn call_static_requestPermission(instance: *runtime.Instance, absolute: webidl.Opt(bool)) anyerror!runtime.JSValue {
    _ = instance;
    _ = absolute;
    return error.NotImplemented;
}
