//! Implementation for ContentIndexEvent interface
//!
//! https://wicg.github.io/content-index/spec/#content-index-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const ContentIndexEvent = @import("interfaces").ContentIndexEvent;

pub const State = ContentIndexEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(ContentIndexEvent, dictionaries.ContentIndexEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.ContentIndexEventInit) !void {
    try InternalState.construct(instance, @"type", init_data);
}

pub fn get_id(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .id);
}
