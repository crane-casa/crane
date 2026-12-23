//! Implementation for XRInputSourcesChangeEvent interface
//!
//! https://immersive-web.github.io/webxr/#xrinputsourceschangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const XRInputSourcesChangeEvent = @import("interfaces").XRInputSourcesChangeEvent;

pub const State = XRInputSourcesChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(XRInputSourcesChangeEvent, dictionaries.XRInputSourcesChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.XRInputSourcesChangeEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_session(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .session);
}

pub fn get_added(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .added);
}

pub fn get_removed(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .removed);
}
