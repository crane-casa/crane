//! Implementation for VideoColorSpace interface
//!
//! https://w3c.github.io/webcodecs/#videocolorspace

const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const enums = @import("enums");
const runtime = @import("runtime");
const webidl = @import("webidl");
const VideoColorSpace = @import("interfaces").VideoColorSpace;

pub const State = VideoColorSpace.State;

/// Its four internal slots are its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryObject(VideoColorSpace, dictionaries.VideoColorSpaceInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// WebCodecs 9.9.2: each member that `init_data` has is assigned to the internal slot of its name, and the others are null.
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(dictionaries.VideoColorSpaceInit)) !void {
    try InternalState.keep(instance, init_data);
}

pub fn get_primaries(instance: *runtime.Instance) anyerror!?enums.VideoColorPrimaries {
    return InternalState.get(instance, .primaries);
}

pub fn get_transfer(instance: *runtime.Instance) anyerror!?enums.VideoTransferCharacteristics {
    return InternalState.get(instance, .transfer);
}

pub fn get_matrix(instance: *runtime.Instance) anyerror!?enums.VideoMatrixCoefficients {
    return InternalState.get(instance, .matrix);
}

pub fn get_fullRange(instance: *runtime.Instance) anyerror!?bool {
    return InternalState.get(instance, .fullRange);
}
