//! Implementation for RTCError interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcerror-interface

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const enums = @import("enums");
const runtime = @import("runtime");
const webidl = @import("webidl");
const RTCError = @import("interfaces").RTCError;

pub const State = RTCError.State;

/// What it has beside a DOMException's: its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(RTCError, dictionaries.RTCErrorInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// WebRTC 11.1.1, the constructor steps.
pub fn call_constructor(instance: *runtime.Instance, init_data: dictionaries.RTCErrorInit, message: webidl.Opt(runtime.DOMString)) !void {
    // 4. "Invoke the DOMException constructor of e with the message argument set to message and the name argument set to
    // "OperationError". This name does not have a mapping to a legacy code so e.code will return 0."
    try dom.dom_exceptions.initialize(instance, "OperationError", if (message.was_passed) message.value.asSlice() else "");
    // 5. "Set all RTCError attributes of e to the value of the corresponding attribute in init if it is present, otherwise set it to
    // null."
    try InternalState.keep(instance, init_data);
}

pub fn get_errorDetail(instance: *runtime.Instance) anyerror!enums.RTCErrorDetailType {
    return InternalState.get(instance, .errorDetail);
}

pub fn get_sdpLineNumber(instance: *runtime.Instance) anyerror!?i32 {
    return InternalState.get(instance, .sdpLineNumber);
}

pub fn get_sctpCauseCode(instance: *runtime.Instance) anyerror!?i32 {
    return InternalState.get(instance, .sctpCauseCode);
}

pub fn get_receivedAlert(instance: *runtime.Instance) anyerror!?u32 {
    return InternalState.get(instance, .receivedAlert);
}

pub fn get_sentAlert(instance: *runtime.Instance) anyerror!?u32 {
    return InternalState.get(instance, .sentAlert);
}

/// WebRTC's identity specification, 11.1.
pub fn get_httpRequestStatusCode(instance: *runtime.Instance) anyerror!?i32 {
    return InternalState.get(instance, .httpRequestStatusCode);
}
