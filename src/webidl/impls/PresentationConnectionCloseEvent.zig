//! Implementation for PresentationConnectionCloseEvent interface
//!
//! https://w3c.github.io/presentation-api/#interface-presentationconnectioncloseevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const PresentationConnectionCloseEvent = @import("interfaces").PresentationConnectionCloseEvent;

pub const State = PresentationConnectionCloseEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PresentationConnectionCloseEvent, dictionaries.PresentationConnectionCloseEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.PresentationConnectionCloseEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_reason(instance: *runtime.Instance) anyerror!enums.PresentationConnectionCloseReason {
    return InternalState.get(instance, .reason);
}

pub fn get_message(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .message);
}
