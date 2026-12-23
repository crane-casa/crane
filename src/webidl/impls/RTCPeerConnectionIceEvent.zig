//! Implementation for RTCPeerConnectionIceEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcpeerconnectioniceevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const RTCPeerConnectionIceEvent = @import("interfaces").RTCPeerConnectionIceEvent;

pub const State = RTCPeerConnectionIceEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCPeerConnectionIceEvent, dictionaries.RTCPeerConnectionIceEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.RTCPeerConnectionIceEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_candidate(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .candidate);
}

pub fn get_url(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .url);
}
