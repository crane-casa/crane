//! WebCodecs 8, "Encoded Media Interfaces (Chunks)": an EncodedAudioChunk and an EncodedVideoChunk are one thing under two names -
//! the same internal slots, constructor, copyTo() and serialization (specs/w3c/webcodecs.md) - so they are made here, once.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");

const Instance = runtime.Instance;
const exception_text = runtime.exception_text;

/// The state (runtime.OwnState, by value in the chunk) and the steps of the chunk `Interface`, whose constructor takes `Init`.
pub fn EncodedChunk(comptime Interface: type, comptime Init: type) type {
    return struct {
        const Self = @This();
        const Own = runtime.OwnState(Interface.State, Self);
        pub const embedded_in_state = true;

        type: @FieldType(Init, "type") = ._delta_,
        timestamp: i64 = 0,
        duration: ?u64 = null,
        /// [[internal data]], as long as [[byte length]]: OWNED (runtime.allocatorOf).
        data: []const u8 = &.{},

        pub fn initOwn(chunk: *Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
            Own.createFor(Made, chunk).* = .{};
        }

        pub fn deinitOwn(chunk: *Instance) void {
            const self = Own.get(chunk) orelse return;
            runtime.allocatorOf(chunk).free(self.data);
            Own.remove(chunk);
        }

        /// The slots, for an attribute to return one.
        pub fn of(chunk: *const Instance) error{InvalidStateError}!*Self {
            return Own.get(chunk) orelse error.InvalidStateError;
        }

        /// 8.1.2 and 8.2.2, the constructor.
        pub fn construct(chunk: *Instance, init: Init) !void {
            const realm = chunk.ctx;
            const self = try of(chunk);
            const transfer: []const runtime.JSValue = init.transfer orelse &.{};
            // 1. "If init.transfer contains more than one reference to the same ArrayBuffer, then throw a DataCloneError
            // DOMException."
            for (transfer, 0..) |buffer, i| for (transfer[0..i]) |earlier| {
                if (engine.sameObject(buffer, earlier)) return exception_text.fail(error.DataCloneError, "An ArrayBuffer is in 'transfer' twice.");
            };
            // 2. "For each transferable in init.transfer: if [[Detached]] internal slot is true, then throw a DataCloneError
            // DOMException." So does one that step 4 could not detach, a WebAssembly memory's (Blink's TransferArrayBufferForSpan).
            for (transfer) |buffer| {
                if (!engine.canTransferArrayBuffer(realm, buffer)) return exception_text.fail(error.DataCloneError, "An ArrayBuffer in 'transfer' is detached already, or cannot be.");
            }
            // 3. "Let chunk be a new [...] object, initialized as follows": 3.1-3.4 the slots, 3.6 "Assign a copy of init.data to
            // [[internal data]]". (3.5 is an optimization that a user agent MAY make where the data's own buffer is transferred.)
            const data = init.data.jsValue(runtime.JSValue) orelse return error.TypeError;
            self.data = try engine.getCopyOfAllowSharedBufferSourceBytes(realm, data, runtime.allocatorOf(chunk)) orelse return error.TypeError;
            self.type = init.type;
            self.timestamp = init.timestamp;
            self.duration = init.duration;
            // 4. "For each transferable in init.transfer: perform DetachArrayBuffer on transferable."
            for (transfer) |buffer| (engine.transferArrayBuffer(realm, buffer) catch continue).release();
        }

        /// 8.1.4 and 8.2.4, copyTo(destination).
        pub fn copyTo(chunk: *Instance, destination: anytype) !void {
            const self = try of(chunk);
            const buffer = destination.jsValue(runtime.JSValue) orelse return error.TypeError;
            // 1. "If [[byte length]] is greater than the [[byte length]] of destination, throw a TypeError." 2. "Copy the [[internal
            // data]] into destination."
            if (!engine.writeIntoBufferSource(chunk.ctx, buffer, self.data))
                return exception_text.failWith(error.TypeError, "The destination has room for fewer than the chunk's {d} bytes.", .{self.data.len});
        }

        /// 8.1.5 and 8.2.5, the serialization steps.
        pub fn serialize(chunk: *Instance, serialized: *runtime.SerializationRecord) !void {
            const self = Own.get(chunk) orelse return error.DataCloneError;
            // 1. "If forStorage is true, throw a DataCloneError."
            if (serialized.for_storage) return error.DataCloneError;
            // 2. "For each [...] internal slot in value, assign the value of each internal slot to a field in serialized with the same
            // name as the internal slot."
            try serialized.writeString(@tagName(self.type));
            try serialized.writeInt64(self.timestamp);
            try serialized.writeBool(self.duration != null);
            try serialized.writeUint64(self.duration orelse 0);
            try serialized.writeBytes(self.data);
        }

        /// The deserialization steps: "For all named fields in serialized, assign the value of each named field to the [...] internal
        /// slot in value with the same name as the named field."
        pub fn deserialize(serialized: *runtime.DeserializationRecord, chunk: *Instance) !void {
            const self = Own.get(chunk) orelse return error.DataCloneError;
            self.type = std.meta.stringToEnum(@TypeOf(self.type), try serialized.readString()) orelse return error.DataCloneError;
            self.timestamp = try serialized.readInt64();
            const timed = try serialized.readBool();
            const duration = try serialized.readUint64();
            self.duration = if (timed) duration else null;
            self.data = try runtime.allocatorOf(chunk).dupe(u8, try serialized.readBytes());
        }
    };
}
