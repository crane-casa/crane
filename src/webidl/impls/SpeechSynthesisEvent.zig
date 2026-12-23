//! Implementation for SpeechSynthesisEvent interface
//!
//! https://webaudio.github.io/web-speech-api/#speechsynthesisevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const SpeechSynthesisEvent = @import("interfaces").SpeechSynthesisEvent;

pub const State = SpeechSynthesisEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SpeechSynthesisEvent, dictionaries.SpeechSynthesisEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.SpeechSynthesisEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_utterance(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .utterance);
}

pub fn get_charIndex(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .charIndex);
}

pub fn get_charLength(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .charLength);
}

pub fn get_elapsedTime(instance: *runtime.Instance) anyerror!f32 {
    return InternalState.get(instance, .elapsedTime);
}

pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .name);
}
