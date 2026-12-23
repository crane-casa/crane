//! Implementation for PictureInPictureEvent interface
//!
//! https://w3c.github.io/picture-in-picture/#event-types

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const PictureInPictureEvent = @import("interfaces").PictureInPictureEvent;

pub const State = PictureInPictureEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PictureInPictureEvent, dictionaries.PictureInPictureEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.PictureInPictureEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_pictureInPictureWindow(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .pictureInPictureWindow);
}
