//! Implementation for MIDIConnectionEvent interface
//!
//! https://webaudio.github.io/web-midi-api/#midiconnectionevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const MIDIConnectionEvent = @import("interfaces").MIDIConnectionEvent;

pub const State = MIDIConnectionEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(MIDIConnectionEvent, dictionaries.MIDIConnectionEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.MIDIConnectionEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_port(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .port);
}
