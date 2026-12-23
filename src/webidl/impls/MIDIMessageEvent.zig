//! Implementation for MIDIMessageEvent interface
//!
//! https://webaudio.github.io/web-midi-api/#midimessageevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const MIDIMessageEvent = @import("interfaces").MIDIMessageEvent;

pub const State = MIDIMessageEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(MIDIMessageEvent, dictionaries.MIDIMessageEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.MIDIMessageEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_data(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .data);
}
