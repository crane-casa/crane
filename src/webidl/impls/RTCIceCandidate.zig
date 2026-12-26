//! Implementation for RTCIceCandidate interface
//!
//! https://w3c.github.io/webrtc-pc/#rtcicecandidate-interface

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const enums = @import("enums");
const runtime = @import("runtime");
const webidl = @import("webidl");
const RTCIceCandidate = @import("interfaces").RTCIceCandidate;

pub const State = RTCIceCandidate.State;

/// What its attributes return: its dictionary's members, and what `candidate` says.
const Attributes = struct {
    candidate: runtime.DOMString,
    sdpMid: ?runtime.DOMString,
    sdpMLineIndex: ?u16,
    foundation: ?runtime.DOMString = null,
    component: ?enums.RTCIceComponent = null,
    priority: ?u32 = null,
    address: ?runtime.DOMString = null,
    protocol: ?enums.RTCIceProtocol = null,
    port: ?u16 = null,
    type: ?enums.RTCIceCandidateType = null,
    tcpType: ?enums.RTCIceTcpCandidateType = null,
    relatedAddress: ?runtime.DOMString = null,
    relatedPort: ?u16 = null,
    usernameFragment: ?runtime.DOMString,
    relayProtocol: ?enums.RTCIceServerTransportProtocol,
    url: ?runtime.USVString,
};
/// It keeps them as an event keeps its dictionary's (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(RTCIceCandidate, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// WebRTC 4.8.1.1, the constructor.
pub fn call_constructor(instance: *runtime.Instance, candidateInitDict: webidl.Opt(dictionaries.RTCLocalIceCandidateInit)) !void {
    const given: dictionaries.RTCLocalIceCandidateInit = if (candidateInitDict.was_passed) candidateInitDict.value else .{ .base = .{} };
    // 1. "If both the sdpMid and sdpMLineIndex members of candidateInitDict are null, throw a TypeError."
    if (given.base.sdpMid == null and given.base.sdpMLineIndex == null)
        return runtime.exception_text.fail(error.TypeError, "'sdpMid' and 'sdpMLineIndex' are both null.");
    // 2. "Return the result of creating an RTCIceCandidate with candidateInitDict": 1-3. "Create internal slots for the following
    // attributes [...], initialized to their namesakes in candidateInitDict", and the others to null.
    const candidate: runtime.DOMString = given.base.candidate orelse .initEmpty();
    var attributes: Attributes = .{
        .candidate = candidate,
        .sdpMid = given.base.sdpMid,
        .sdpMLineIndex = given.base.sdpMLineIndex,
        .usernameFragment = given.base.usernameFragment,
        .relayProtocol = given.relayProtocol,
        .url = given.url,
    };
    // 4. "Let candidate be the candidate dictionary member of candidateInitDict. If candidate is not an empty string": what it says,
    // where it is well formed.
    if (dom.ice_candidates.parse(candidate.asSlice())) |fields| {
        attributes.foundation = .initInterned(fields.foundation);
        attributes.component = fields.component;
        attributes.priority = fields.priority;
        attributes.address = .initInterned(fields.address);
        attributes.protocol = fields.protocol;
        attributes.port = fields.port;
        attributes.type = fields.type;
        attributes.tcpType = fields.tcp_type;
        if (fields.related_address) |address| attributes.relatedAddress = .initInterned(address);
        attributes.relatedPort = fields.related_port;
    }
    try InternalState.keep(instance, attributes);
}

pub fn get_candidate(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .candidate);
}

pub fn get_sdpMid(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .sdpMid);
}

pub fn get_sdpMLineIndex(instance: *runtime.Instance) anyerror!?u16 {
    return InternalState.get(instance, .sdpMLineIndex);
}

pub fn get_foundation(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .foundation);
}

pub fn get_component(instance: *runtime.Instance) anyerror!?enums.RTCIceComponent {
    return InternalState.get(instance, .component);
}

pub fn get_priority(instance: *runtime.Instance) anyerror!?u32 {
    return InternalState.get(instance, .priority);
}

pub fn get_address(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .address);
}

pub fn get_protocol(instance: *runtime.Instance) anyerror!?enums.RTCIceProtocol {
    return InternalState.get(instance, .protocol);
}

pub fn get_port(instance: *runtime.Instance) anyerror!?u16 {
    return InternalState.get(instance, .port);
}

pub fn get_type(instance: *runtime.Instance) anyerror!?enums.RTCIceCandidateType {
    return InternalState.get(instance, .type);
}

pub fn get_tcpType(instance: *runtime.Instance) anyerror!?enums.RTCIceTcpCandidateType {
    return InternalState.get(instance, .tcpType);
}

pub fn get_relatedAddress(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .relatedAddress);
}

pub fn get_relatedPort(instance: *runtime.Instance) anyerror!?u16 {
    return InternalState.get(instance, .relatedPort);
}

pub fn get_usernameFragment(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return InternalState.get(instance, .usernameFragment);
}

pub fn get_relayProtocol(instance: *runtime.Instance) anyerror!?enums.RTCIceServerTransportProtocol {
    return InternalState.get(instance, .relayProtocol);
}

pub fn get_url(instance: *runtime.Instance) anyerror!?runtime.USVString {
    return InternalState.get(instance, .url);
}

/// "For each attribute identifier attr in «candidate, sdpMid, sdpMLineIndex, usernameFragment»: let value be the result of getting the
/// underlying value of the attribute [...]. Set json[attr] to value." relayProtocol and url "do not survive stringification".
pub fn call_toJSON(instance: *runtime.Instance) anyerror!dictionaries.RTCIceCandidateInit {
    return .{
        .candidate = try InternalState.get(instance, .candidate),
        .sdpMid = try InternalState.get(instance, .sdpMid),
        .sdpMLineIndex = try InternalState.get(instance, .sdpMLineIndex),
        .usernameFragment = try InternalState.get(instance, .usernameFragment),
    };
}
