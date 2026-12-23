//! Implementation for ClipboardChangeEvent interface
//!
//! https://w3c.github.io/clipboard-apis/#clipboardchangeevent

const runtime = @import("runtime");
const engine = @import("engine");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const ClipboardChangeEvent = @import("interfaces").ClipboardChangeEvent;

pub const State = ClipboardChangeEvent.State;
/// What the attributes are initialized to: changeId as a bigint.
const Members = struct { base: dictionaries.EventInit, changeId: runtime.JSValue, types: []const runtime.DOMString };
pub const InternalState = dictionary_event.DictionaryEvent(ClipboardChangeEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.ClipboardChangeEventInit)) !void {
    const given: dictionaries.ClipboardChangeEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{} };
    // The binding hands a bigint member over as it was given, so its conversion is here, and its default, 0: what false
    // converts to.
    const change_id = try engine.convertToBigInt(instance.ctx, given.changeId orelse .fromBoolean(false));
    defer change_id.release();
    try InternalState.construct(instance, @"type", Members{ .base = given.base, .changeId = change_id.value, .types = given.types orelse &.{} });
}

pub fn get_types(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .types);
}

pub fn get_changeId(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .changeId);
}
