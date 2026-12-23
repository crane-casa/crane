//! Implementation for XRSessionEvent interface
//!
//! https://immersive-web.github.io/webxr/#xrsessionevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const XRSessionEvent = @import("interfaces").XRSessionEvent;

pub const State = XRSessionEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(XRSessionEvent, dictionaries.XRSessionEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.XRSessionEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_session(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .session);
}
