//! Implementation for SpeechRecognitionErrorEvent interface
//!
//! https://webaudio.github.io/web-speech-api/#speechrecognitionerrorevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const dictionary_event = @import("dom").dictionary_event;
const SpeechRecognitionErrorEvent = @import("interfaces").SpeechRecognitionErrorEvent;

pub const State = SpeechRecognitionErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SpeechRecognitionErrorEvent, dictionaries.SpeechRecognitionErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.SpeechRecognitionErrorEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_error(instance: *runtime.Instance) anyerror!enums.SpeechRecognitionErrorCode {
    return InternalState.get(instance, .@"error");
}

pub fn get_message(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .message);
}
