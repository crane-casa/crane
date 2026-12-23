//! Implementation for BlobEvent interface
//!
//! https://w3c.github.io/mediacapture-record/#blobevent-section

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const typedefs = @import("typedefs");
const dictionary_event = @import("dom").dictionary_event;
const BlobEvent = @import("interfaces").BlobEvent;

pub const State = BlobEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(BlobEvent, dictionaries.BlobEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.BlobEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_data(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .data);
}

/// Not given, it is NaN: the text gives the member no default and the attribute no null. Blink's BlobEvent keeps NaN
/// (modules/mediarecorder/blob_event.cc), and WPT's BlobEvent-constructor.html asks for it.
pub fn get_timecode(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return (try InternalState.get(instance, .timecode)) orelse @import("std").math.nan(f64);
}
