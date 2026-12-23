//! Implementation for MediaKeyMessageEvent interface
//!
//! https://w3c.github.io/encrypted-media/#mediakeymessageevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const MediaKeyMessageEvent = @import("interfaces").MediaKeyMessageEvent;

pub const State = MediaKeyMessageEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(MediaKeyMessageEvent, dictionaries.MediaKeyMessageEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.MediaKeyMessageEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_messageType(instance: *runtime.Instance) anyerror!enums.MediaKeyMessageType {
    return InternalState.get(instance, .messageType);
}

pub fn get_message(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .message);
}
