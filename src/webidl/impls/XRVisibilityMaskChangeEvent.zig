//! Implementation for XRVisibilityMaskChangeEvent interface
//!
//! https://immersive-web.github.io/webxr/#xrvisibilitymaskchangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const XRVisibilityMaskChangeEvent = @import("interfaces").XRVisibilityMaskChangeEvent;

pub const State = XRVisibilityMaskChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(XRVisibilityMaskChangeEvent, dictionaries.XRVisibilityMaskChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.XRVisibilityMaskChangeEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_session(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .session);
}

pub fn get_eye(instance: *runtime.Instance) anyerror!enums.XREye {
    return InternalState.get(instance, .eye);
}

pub fn get_index(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .index);
}

pub fn get_vertices(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .vertices);
}

pub fn get_indices(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .indices);
}
