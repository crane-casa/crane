//! Implementation for XRInputSourceEvent interface
//!
//! https://immersive-web.github.io/webxr/#xrinputsourceevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const XRInputSourceEvent = @import("interfaces").XRInputSourceEvent;

pub const State = XRInputSourceEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(XRInputSourceEvent, dictionaries.XRInputSourceEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.XRInputSourceEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_frame(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .frame);
}

pub fn get_inputSource(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .inputSource);
}
