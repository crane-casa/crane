//! Implementation for PortalActivateEvent interface
//!
//! https://wicg.github.io/portals/#the-portalactivateevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const PortalActivateEvent = @import("interfaces").PortalActivateEvent;

pub const State = PortalActivateEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PortalActivateEvent, dictionaries.PortalActivateEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PortalActivateEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_data(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .data);
}

/// Operation: adoptPredecessor
pub fn call_adoptPredecessor(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return error.NotImplemented;
}
