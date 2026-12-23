//! Implementation for PushMessageData interface
//!
//! https://w3c.github.io/push-api/#pushmessagedata-interface

const std = @import("std");
const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const encoding = @import("encoding");
const engine = @import("engine");
const PushMessageData = @import("interfaces").PushMessageData;

pub const State = PushMessageData.State;
/// Its bytes, "set on creation": the object's from then on (the realm's allocator's).
pub const construction_args = .{"bytes"};
pub const InternalState = struct {
    pub const embedded_in_state = true;
    bytes: []const u8 = &.{},
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    Own.createFor(Made, instance).* = .{ .bytes = if (@hasField(@TypeOf(args), "bytes")) args.bytes else &.{} };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |own| instance.ctx.allocator.free(own.bytes);
    Own.remove(instance);
}

fn bytesOf(instance: *runtime.Instance) []const u8 {
    return if (Own.get(instance)) |own| own.bytes else &.{};
}

/// "Return an ArrayBuffer whose contents are this's bytes."
pub fn call_arrayBuffer(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try engine.createArrayBuffer(instance.ctx, bytesOf(instance))).take();
}

/// "Return a new Blob object whose contents are this's bytes."
pub fn call_blob(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // The part is this object's bytes; "process blob parts" copies them, and only reads.
    var bytes: webidl.ArrayBuffer = .{ .data = @constCast(bytesOf(instance)), .detached = false };
    const parts = [_]typedefs.BlobPart{.{ .buffer_source = .{ .array_buffer = &bytes } }};
    return interfaces.Blob.call_constructor(instance.ctx, webidl.Opt([]const typedefs.BlobPart).passed(&parts), webidl.Opt(dictionaries.BlobPropertyBag).notPassed());
}

/// "Return a new Uint8Array backed by an ArrayBuffer whose contents are this's bytes."
pub fn call_bytes(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const bytes = bytesOf(instance);
    const buffer = try engine.createArrayBuffer(instance.ctx, bytes);
    defer buffer.release();
    return (try engine.createArrayBufferView(instance.ctx, .uint8_array, buffer.value, 0, bytes.len)).take();
}

/// "Return the result of parsing JSON bytes to a JavaScript value": a SyntaxError is thrown.
pub fn call_json(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try engine.parseJsonToValue(instance.ctx, bytesOf(instance))).take();
}

/// "Return the result of running UTF-8 decode on this's bytes."
pub fn call_text(instance: *runtime.Instance) anyerror!runtime.USVString {
    const allocator = instance.ctx.allocator;
    const code_units = try encoding.utf8Decode(allocator, bytesOf(instance));
    defer allocator.free(code_units);
    return std.unicode.utf16LeToUtf8Alloc(allocator, code_units);
}
