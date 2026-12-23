//! Implementation for CaptureActionEvent interface
//!
//! https://w3c.github.io/mediacapture-handle/actions/#capture-action-event

const std = @import("std");
const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const CaptureActionEvent = @import("interfaces").CaptureActionEvent;

pub const State = CaptureActionEvent.State;
/// What the attribute is initialized to: a CaptureAction, of which the dictionary's member is only the string.
const Members = struct { base: dictionaries.EventInit, action: enums.CaptureAction };
pub const InternalState = dictionary_event.DictionaryEvent(CaptureActionEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The constructor takes no type: "captureaction" is the one the user agent fires the event with. An action that names no
/// CaptureAction is a TypeError, as WebIDL's conversion to the attribute's type is; one not given is the first of them,
/// since the attribute has no null and the text is silent.
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(dictionaries.CaptureActionEventInit)) !void {
    const given: dictionaries.CaptureActionEventInit = if (init_data.was_passed) init_data.value else .{ .base = .{} };
    const action: enums.CaptureAction = if (given.action) |named| for (enums.CaptureAction.idl_values, 0..) |value, i| {
        if (std.mem.eql(u8, value, named.asSlice())) break @fromBackingInt(@intCast(i));
    } else return error.TypeError else ._next_;
    try InternalState.construct(instance, .initInterned("captureaction"), Members{ .base = given.base, .action = action });
}

pub fn get_action(instance: *runtime.Instance) anyerror!enums.CaptureAction {
    return InternalState.get(instance, .action);
}
