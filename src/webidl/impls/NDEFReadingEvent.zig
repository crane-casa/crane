//! Implementation for NDEFReadingEvent interface
//!
//! https://w3c-cg.github.io/web-nfc/#the-ndefreadingevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const interfaces = @import("interfaces");
const dictionary_event = @import("dom").dictionary_event;
const NDEFReadingEvent = @import("interfaces").NDEFReadingEvent;

pub const State = NDEFReadingEvent.State;
/// What the attributes are initialized to: the message made from the dictionary's.
const Members = struct { base: dictionaries.EventInit, serialNumber: runtime.DOMString, message: *runtime.Instance };
pub const InternalState = dictionary_event.DictionaryEvent(NDEFReadingEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The event constructing steps (Web NFC, "The NDEFReadingEvent interface").
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, readingEventInitDict: dictionaries.NDEFReadingEventInit) !void {
    const given = readingEventInitDict.serialNumber;
    var made: dictionary_event.MadeObjects(1) = .{};
    errdefer made.release();
    try InternalState.construct(instance, @"type", Members{
        .base = readingEventInitDict.base,
        // 1. serialNumber: the member, or the empty string when it is not present or is null.
        .serialNumber = (if (given.was_passed) given.value else null) orelse .initEmpty(),
        // 2-3. message: a new NDEFMessage, made from the dictionary's by its constructor's own steps, whose failure is this one's.
        .message = made.add(try interfaces.NDEFMessage.call_constructor(instance.ctx, readingEventInitDict.message)),
    });
}

pub fn get_serialNumber(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .serialNumber);
}

pub fn get_message(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .message);
}
