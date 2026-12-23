//! Implementation for OfflineAudioCompletionEvent interface
//!
//! https://webaudio.github.io/web-audio-api/#offlineaudiocompletionevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const OfflineAudioCompletionEvent = @import("interfaces").OfflineAudioCompletionEvent;

pub const State = OfflineAudioCompletionEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(OfflineAudioCompletionEvent, dictionaries.OfflineAudioCompletionEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.OfflineAudioCompletionEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_renderedBuffer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .renderedBuffer);
}
