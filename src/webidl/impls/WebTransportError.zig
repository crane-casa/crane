//! Implementation for WebTransportError interface
//!
//! https://w3c.github.io/webtransport/#web-transport-error-interface

const std = @import("std");
const dictionaries = @import("dictionaries");
const dom = @import("dom");
const enums = @import("enums");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const WebTransportError = interfaces.WebTransportError;

pub const State = WebTransportError.State;

/// [[Source]] and [[StreamErrorCode]], its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(WebTransportError, dictionaries.WebTransportErrorOptions);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// WebTransport 12.2, the constructor steps.
pub fn call_constructor(instance: *runtime.Instance, message: webidl.Opt(runtime.DOMString), options: webidl.Opt(dictionaries.WebTransportErrorOptions)) !void {
    // 1-2. "Set this's name to "WebTransportError". Set this's message to message." No legacy code has the name: `code` is 0.
    try dom.dom_exceptions.initialize(instance, "WebTransportError", if (message.was_passed) message.value.asSlice() else "");
    // 3. "Set this's internal slots as follows: [[Source]]: options.source; [[StreamErrorCode]]: options.streamErrorCode."
    try InternalState.keep(instance, options);
}

pub fn get_source(instance: *runtime.Instance) anyerror!enums.WebTransportErrorSource {
    return InternalState.get(instance, .source);
}

pub fn get_streamErrorCode(instance: *runtime.Instance) anyerror!?u32 {
    return InternalState.get(instance, .streamErrorCode);
}

/// WebTransport 12.4, the serialization steps, given `value` and `serialized`.
pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    // 1. "Run the DOMException serialization steps given value and serialized."
    try interfaces.DOMException.serializationSteps(value, serialized);
    // 2-3. "Set serialized.[[Source]] to value.[[Source]]. Set serialized.[[StreamErrorCode]] to value.[[StreamErrorCode]]."
    try serialized.writeString(@tagName(try InternalState.get(value, .source)));
    const code = try InternalState.get(value, .streamErrorCode);
    try serialized.writeBool(code != null);
    try serialized.writeUint32(code orelse 0);
}

/// The deserialization steps, which are those the other way round.
pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, target_realm: runtime.Context) !void {
    try interfaces.DOMException.deserializationSteps(serialized, value, target_realm);
    const source = std.meta.stringToEnum(enums.WebTransportErrorSource, try serialized.readString()) orelse return error.DataCloneError;
    const given = try serialized.readBool();
    const code = try serialized.readUint32();
    try InternalState.keep(value, @as(dictionaries.WebTransportErrorOptions, .{ .source = source, .streamErrorCode = if (given) code else null }));
}
