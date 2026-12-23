//! Implementation for RTCDTMFToneChangeEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcdtmftonechangeevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const RTCDTMFToneChangeEvent = @import("interfaces").RTCDTMFToneChangeEvent;

pub const State = RTCDTMFToneChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCDTMFToneChangeEvent, dictionaries.RTCDTMFToneChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.RTCDTMFToneChangeEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_tone(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .tone);
}
