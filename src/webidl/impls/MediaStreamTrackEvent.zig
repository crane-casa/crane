//! Implementation for MediaStreamTrackEvent interface
//!
//! https://w3c.github.io/mediacapture-main/#mediastreamtrackevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const MediaStreamTrackEvent = @import("interfaces").MediaStreamTrackEvent;

pub const State = MediaStreamTrackEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(MediaStreamTrackEvent, dictionaries.MediaStreamTrackEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.MediaStreamTrackEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_track(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .track);
}
