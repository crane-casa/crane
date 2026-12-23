//! Implementation for CapturedMouseEvent interface
//!
//! https://screen-share.github.io/captured-mouse-events/#captured-mouse-change-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const CapturedMouseEvent = @import("interfaces").CapturedMouseEvent;

pub const State = CapturedMouseEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(CapturedMouseEvent, dictionaries.CapturedMouseEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The constructor's first step: a surface position is two coordinates of a point on the surface, or -1 and -1 for none -
/// anything else is a RangeError (Blink's AreSurfaceCoordinatesValid, modules/mediastream/captured_mouse_event.cc).
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.CapturedMouseEventInit)) !void {
    const given: dictionaries.CapturedMouseEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{} };
    const x = given.surfaceX orelse -1;
    const y = given.surfaceY orelse -1;
    if (!(x >= 0 and y >= 0) and !(x == -1 and y == -1)) return error.RangeError;
    try InternalState.construct(instance, @"type", given);
}

pub fn get_surfaceX(instance: *runtime.Instance) anyerror!i32 {
    return InternalState.get(instance, .surfaceX);
}

pub fn get_surfaceY(instance: *runtime.Instance) anyerror!i32 {
    return InternalState.get(instance, .surfaceY);
}
