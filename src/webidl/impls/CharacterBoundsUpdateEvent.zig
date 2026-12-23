//! Implementation for CharacterBoundsUpdateEvent interface
//!
//! https://w3c.github.io/edit-context/#characterboundsupdateevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const CharacterBoundsUpdateEvent = @import("interfaces").CharacterBoundsUpdateEvent;

pub const State = CharacterBoundsUpdateEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(CharacterBoundsUpdateEvent, dictionaries.CharacterBoundsUpdateEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, options: webidl.Opt(dictionaries.CharacterBoundsUpdateEventInit)) !void {
    try InternalState.construct(instance, @"type", options);
}

pub fn get_rangeStart(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .rangeStart);
}

pub fn get_rangeEnd(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .rangeEnd);
}
