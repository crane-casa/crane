//! Implementation for PresentationConnectionAvailableEvent interface
//!
//! https://w3c.github.io/presentation-api/#interface-presentationconnectionavailableevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const PresentationConnectionAvailableEvent = @import("interfaces").PresentationConnectionAvailableEvent;

pub const State = PresentationConnectionAvailableEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PresentationConnectionAvailableEvent, dictionaries.PresentationConnectionAvailableEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.PresentationConnectionAvailableEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_connection(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .connection);
}
