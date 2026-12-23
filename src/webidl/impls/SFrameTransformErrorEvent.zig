//! Implementation for SFrameTransformErrorEvent interface
//!
//! https://w3c.github.io/webrtc-encoded-transform/#sframe-transform-error-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const typedefs = @import("typedefs");
const dictionary_event = @import("dom").dictionary_event;
const SFrameTransformErrorEvent = @import("interfaces").SFrameTransformErrorEvent;

pub const State = SFrameTransformErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SFrameTransformErrorEvent, dictionaries.SFrameTransformErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.SFrameTransformErrorEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_errorType(instance: *runtime.Instance) anyerror!enums.SFrameTransformErrorEventType {
    return InternalState.get(instance, .errorType);
}

pub fn get_keyID(instance: *runtime.Instance) anyerror!?typedefs.CryptoKeyID {
    return InternalState.get(instance, .keyID);
}

pub fn get_frame(instance: *runtime.Instance) anyerror!typedefs.RTCEncodedVideoFrameOrRTCEncodedAudioFrame {
    return InternalState.get(instance, .frame);
}
