//! Implementation for RTCPeerConnectionIceErrorEvent interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcpeerconnectioniceerrorevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const RTCPeerConnectionIceErrorEvent = @import("interfaces").RTCPeerConnectionIceErrorEvent;

pub const State = RTCPeerConnectionIceErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(RTCPeerConnectionIceErrorEvent, dictionaries.RTCPeerConnectionIceErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.RTCPeerConnectionIceErrorEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_address(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .address);
}

pub fn get_port(instance: *runtime.Instance) anyerror!?u16 {
    return InternalState.get(instance, .port);
}

/// Not given, it is the empty string, and so is errorText: neither attribute has a null, nor its member a default. Blink's
/// null String of the event reads so (modules/peerconnection/rtc_peer_connection_ice_error_event.h).
pub fn get_url(instance: *runtime.Instance) anyerror!runtime.USVString {
    return (try InternalState.get(instance, .url)) orelse "";
}

pub fn get_errorCode(instance: *runtime.Instance) anyerror!u16 {
    return InternalState.get(instance, .errorCode);
}

pub fn get_errorText(instance: *runtime.Instance) anyerror!runtime.USVString {
    return (try InternalState.get(instance, .errorText)) orelse "";
}
