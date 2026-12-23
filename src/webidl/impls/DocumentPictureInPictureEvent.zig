//! Implementation for DocumentPictureInPictureEvent interface
//!
//! https://wicg.github.io/document-picture-in-picture/#documentpictureinpictureevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const DocumentPictureInPictureEvent = @import("interfaces").DocumentPictureInPictureEvent;

pub const State = DocumentPictureInPictureEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(DocumentPictureInPictureEvent, dictionaries.DocumentPictureInPictureEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.DocumentPictureInPictureEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_window(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .window);
}
