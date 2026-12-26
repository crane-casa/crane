//! Implementation for EncodedAudioChunk interface
//!
//! https://w3c.github.io/webcodecs/#encodedaudiochunk

const dictionaries = @import("dictionaries");
const encoded_chunks = @import("dom").encoded_chunks;
const enums = @import("enums");
const runtime = @import("runtime");
const typedefs = @import("typedefs");
const EncodedAudioChunk = @import("interfaces").EncodedAudioChunk;

pub const State = EncodedAudioChunk.State;

/// Its internal slots, and their steps (dom.encoded_chunks).
pub const InternalState = encoded_chunks.EncodedChunk(EncodedAudioChunk, dictionaries.EncodedAudioChunkInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, init_data: dictionaries.EncodedAudioChunkInit) !void {
    try InternalState.construct(instance, init_data);
}

/// WebCodecs 8.1.3: each attribute returns the internal slot of its name.
pub fn get_type(instance: *runtime.Instance) anyerror!enums.EncodedAudioChunkType {
    return (try InternalState.of(instance)).type;
}

pub fn get_timestamp(instance: *runtime.Instance) anyerror!i64 {
    return (try InternalState.of(instance)).timestamp;
}

pub fn get_duration(instance: *runtime.Instance) anyerror!?u64 {
    return (try InternalState.of(instance)).duration;
}

pub fn get_byteLength(instance: *runtime.Instance) anyerror!u32 {
    return @truncate((try InternalState.of(instance)).data.len);
}

pub fn call_copyTo(instance: *runtime.Instance, destination: typedefs.AllowSharedBufferSource) anyerror!void {
    try InternalState.copyTo(instance, destination);
}

// HTML 2.7.1: a chunk is [Serializable].

pub fn serializationSteps(value: *runtime.Instance, serialized: *runtime.SerializationRecord) !void {
    try InternalState.serialize(value, serialized);
}

pub fn deserializationSteps(serialized: *runtime.DeserializationRecord, value: *runtime.Instance, _: runtime.Context) !void {
    try InternalState.deserialize(serialized, value);
}
