//! Implementation for RTCDataChannelEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcdatachannelevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const RTCDataChannelEvent = @import("interfaces").RTCDataChannelEvent;

pub const State = RTCDataChannelEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCDataChannelEvent, dictionaries.RTCDataChannelEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.RTCDataChannelEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_channel(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .channel);
}
