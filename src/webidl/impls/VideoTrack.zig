//! Implementation for VideoTrack interface
//!
//! HTML 4.8.11.10.1: a track of a media element's resource, as its decoder told it (html.resource_tracks).

const interfaces = @import("interfaces");
const runtime = @import("runtime");
const resource_tracks = @import("html").resource_tracks;
const tracks = resource_tracks.video;
const VideoTrack = interfaces.VideoTrack;

pub const State = VideoTrack.State;

pub const InternalState = resource_tracks.Track;
pub const initOwn = tracks.initTrack;
pub const deinitOwn = tracks.deinitTrack;

pub fn get_id(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return tracks.idOf(instance);
}

pub fn get_kind(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return tracks.kindOf(instance);
}

/// spec: "the label of the track, if it has one, or the empty string otherwise", and no decoder says one.
pub fn get_label(instance: *runtime.Instance) anyerror!runtime.DOMString {
    _ = instance;
    return .initEmpty();
}

/// spec: "the BCP 47 language tag of the language of the track, if it has one, or the empty string otherwise", and no decoder says one.
pub fn get_language(instance: *runtime.Instance) anyerror!runtime.DOMString {
    _ = instance;
    return .initEmpty();
}

pub fn get_selected(instance: *runtime.Instance) anyerror!bool {
    return tracks.isOn(instance);
}

pub fn set_selected(instance: *runtime.Instance, value: bool) anyerror!void {
    return tracks.set(instance, value);
}

/// spec: Media Source Extensions 11: null for a track that no SourceBuffer made, and none makes one here (there is no MediaSource that a media element plays).
pub fn get_sourceBuffer(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    _ = instance;
    return null;
}
