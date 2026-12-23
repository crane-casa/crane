//! Implementation for RTCTrackEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtctrackevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const RTCTrackEvent = @import("interfaces").RTCTrackEvent;

pub const State = RTCTrackEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCTrackEvent, dictionaries.RTCTrackEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.RTCTrackEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_receiver(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .receiver);
}

pub fn get_track(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .track);
}

pub fn get_streams(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .streams);
}

pub fn get_transceiver(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .transceiver);
}
