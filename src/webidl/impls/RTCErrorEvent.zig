//! Implementation for RTCErrorEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcerrorevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const RTCErrorEvent = @import("interfaces").RTCErrorEvent;

pub const State = RTCErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCErrorEvent, dictionaries.RTCErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.RTCErrorEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_error(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .@"error");
}
