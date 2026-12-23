//! Implementation for XRReferenceSpaceEvent interface
//!
//! https://immersive-web.github.io/webxr/#xrreferencespaceevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const XRReferenceSpaceEvent = @import("interfaces").XRReferenceSpaceEvent;

pub const State = XRReferenceSpaceEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(XRReferenceSpaceEvent, dictionaries.XRReferenceSpaceEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.XRReferenceSpaceEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_referenceSpace(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .referenceSpace);
}

pub fn get_transform(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .transform);
}
