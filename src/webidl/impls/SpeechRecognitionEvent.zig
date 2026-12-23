//! Implementation for SpeechRecognitionEvent interface
//!
//! https://webaudio.github.io/web-speech-api/#speechrecognitionevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const SpeechRecognitionEvent = @import("interfaces").SpeechRecognitionEvent;

pub const State = SpeechRecognitionEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SpeechRecognitionEvent, dictionaries.SpeechRecognitionEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.SpeechRecognitionEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_resultIndex(instance: *runtime.Instance) anyerror!u32 {
    return InternalState.get(instance, .resultIndex);
}

pub fn get_results(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .results);
}
