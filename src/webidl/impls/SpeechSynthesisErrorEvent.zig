//! Implementation for SpeechSynthesisErrorEvent interface
//!
//! https://webaudio.github.io/web-speech-api/#speechsynthesiserrorevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const SpeechSynthesisErrorEvent = @import("interfaces").SpeechSynthesisErrorEvent;

pub const State = SpeechSynthesisErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SpeechSynthesisErrorEvent, dictionaries.SpeechSynthesisErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.SpeechSynthesisErrorEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_error(instance: *runtime.Instance) anyerror!enums.SpeechSynthesisErrorCode {
    return InternalState.get(instance, .@"error");
}
