//! Implementation for RTCSessionDescription interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcsessiondescription-class

const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const enums = @import("enums");
const runtime = @import("runtime");
const RTCSessionDescription = @import("interfaces").RTCSessionDescription;

pub const State = RTCSessionDescription.State;

/// What it is: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryObject(RTCSessionDescription, dictionaries.RTCSessionDescriptionInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// WebRTC 4.7.2: "takes a dictionary argument, description, whose content is used to initialize the new RTCSessionDescription object."
pub fn call_constructor(instance: *runtime.Instance, descriptionInitDict: dictionaries.RTCSessionDescriptionInit) !void {
    try InternalState.keep(instance, descriptionInitDict);
}

pub fn get_type(instance: *runtime.Instance) anyerror!enums.RTCSdpType {
    return InternalState.get(instance, .type);
}

pub fn get_sdp(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .sdp);
}
