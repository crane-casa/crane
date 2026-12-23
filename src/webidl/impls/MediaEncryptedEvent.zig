//! Implementation for MediaEncryptedEvent interface
//!
//! https://w3c.github.io/encrypted-media/#mediaencryptedevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const MediaEncryptedEvent = @import("interfaces").MediaEncryptedEvent;

pub const State = MediaEncryptedEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(MediaEncryptedEvent, dictionaries.MediaEncryptedEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.MediaEncryptedEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_initDataType(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .initDataType);
}

pub fn get_initData(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .initData);
}
