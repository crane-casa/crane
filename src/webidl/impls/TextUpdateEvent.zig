//! Implementation for TextUpdateEvent interface
//!
//! https://w3c.github.io/edit-context/#textupdateevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const TextUpdateEvent = @import("interfaces").TextUpdateEvent;

pub const State = TextUpdateEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(TextUpdateEvent, dictionaries.TextUpdateEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, options: webidl.Opt(dictionaries.TextUpdateEventInit)) !void {
    try InternalState.construct(instance, @"type", options);
}

pub fn get_updateRangeStart(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .updateRangeStart);
}

pub fn get_updateRangeEnd(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .updateRangeEnd);
}

pub fn get_text(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .text);
}

pub fn get_selectionStart(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .selectionStart);
}

pub fn get_selectionEnd(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .selectionEnd);
}
