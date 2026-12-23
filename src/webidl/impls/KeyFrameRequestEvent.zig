//! Implementation for KeyFrameRequestEvent interface
//!
//! https://w3c.github.io/webrtc-encoded-transform/#keyframerequestevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const KeyFrameRequestEvent = @import("interfaces").KeyFrameRequestEvent;

pub const State = KeyFrameRequestEvent.State;
/// What the attributes are initialized to: the constructor takes a rid in a dictionary's place.
const Members = struct { base: dictionaries.EventInit, rid: ?runtime.DOMString = null };
pub const InternalState = dictionary_event.DictionaryEvent(KeyFrameRequestEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, rid: webidl.Opt(runtime.DOMString)) !void {
    try InternalState.construct(instance, @"type", Members{ .base = .{}, .rid = if (rid.was_passed) rid.value else null });
}

pub fn get_rid(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .rid);
}
