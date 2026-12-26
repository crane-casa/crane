//! Implementation for AudioTrackList interface
//!
//! HTML 4.8.11.10.1: the audio tracks of a media element's resource (html.resource_tracks).

const interfaces = @import("interfaces");
const runtime = @import("runtime");
const resource_tracks = @import("html").resource_tracks;
const tracks = resource_tracks.audio;
const AudioTrackList = interfaces.AudioTrackList;

pub const State = AudioTrackList.State;

pub const InternalState = resource_tracks.List;
pub const initOwn = tracks.initList;
pub const deinitOwn = tracks.deinitList;

pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return tracks.lengthOf(instance);
}

pub fn call_getter(instance: *runtime.Instance, index: u32) anyerror!*runtime.Instance {
    return tracks.itemOf(instance, index);
}

pub fn call_getTrackById(instance: *runtime.Instance, id: runtime.DOMString) anyerror!?*runtime.Instance {
    return tracks.byId(instance, id.asSlice());
}
