//! Implementation for AnimationPlaybackEvent interface (Web Animations 1
//! 6.12): the finish, cancel and remove events, and script's own.
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#the-animationplaybackevent-interface

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const AnimationPlaybackEvent = interfaces.AnimationPlaybackEvent;

pub const State = AnimationPlaybackEvent.State;

/// Both times: numbers, or the percentages of a timeline that the scrolling drives, which are objects (Web Animations 2 4.15).
pub const InternalState = dictionary_event.DictionaryEvent(AnimationPlaybackEvent, dictionaries.AnimationPlaybackEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// Constructor: DOM "inner event creation steps" with the EventInit part,
/// then currentTime and timelineTime from the dictionary (null by default).
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.AnimationPlaybackEventInit)) !void {
    return InternalState.construct(instance, @"type", eventInitDict);
}

/// Getter for currentTime: the animation's current time when the event was
/// queued, or null.
pub fn get_currentTime(instance: *runtime.Instance) anyerror!?typedefs.CSSNumberish {
    return InternalState.get(instance, .currentTime);
}

/// Getter for timelineTime: its timeline's time when the event was queued,
/// or null.
pub fn get_timelineTime(instance: *runtime.Instance) anyerror!?typedefs.CSSNumberish {
    return InternalState.get(instance, .timelineTime);
}
