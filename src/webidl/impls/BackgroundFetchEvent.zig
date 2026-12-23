//! Implementation for BackgroundFetchEvent interface
//!
//! https://wicg.github.io/background-fetch/#background-fetch-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const BackgroundFetchEvent = @import("interfaces").BackgroundFetchEvent;

pub const State = BackgroundFetchEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(BackgroundFetchEvent, dictionaries.BackgroundFetchEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.BackgroundFetchEventInit) !void {
    try InternalState.construct(instance, @"type", init_data);
}

pub fn get_registration(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .registration);
}
