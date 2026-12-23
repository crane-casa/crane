//! Implementation for ValueEvent interface
//!
//! https://wicg.github.io/observable/#valueevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const ValueEvent = @import("interfaces").ValueEvent;

pub const State = ValueEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(ValueEvent, dictionaries.ValueEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, initDict: webidl.Opt(dictionaries.ValueEventInit)) !void {
    try InternalState.construct(instance, @"type", initDict);
}

pub fn get_value(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .value);
}
