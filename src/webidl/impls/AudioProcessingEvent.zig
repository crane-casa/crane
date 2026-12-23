//! Implementation for AudioProcessingEvent interface
//!
//! https://webaudio.github.io/web-audio-api/#audioprocessingevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const AudioProcessingEvent = @import("interfaces").AudioProcessingEvent;

pub const State = AudioProcessingEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(AudioProcessingEvent, dictionaries.AudioProcessingEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.AudioProcessingEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_playbackTime(instance: *runtime.Instance) anyerror!f64 {
    return InternalState.get(instance, .playbackTime);
}

pub fn get_inputBuffer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .inputBuffer);
}

pub fn get_outputBuffer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .outputBuffer);
}
