//! Implementation for TextFormatUpdateEvent interface
//!
//! https://w3c.github.io/edit-context/#textformatupdateevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const TextFormatUpdateEvent = @import("interfaces").TextFormatUpdateEvent;

pub const State = TextFormatUpdateEvent.State;
/// What the event answers with: its text formats, which are an operation's result and no attribute.
const Members = struct { base: dictionaries.EventInit, textFormats: dictionary_event.Objects };
pub const InternalState = dictionary_event.DictionaryEvent(TextFormatUpdateEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, options: webidl.Opt(dictionaries.TextFormatUpdateEventInit)) !void {
    const given: dictionaries.TextFormatUpdateEventInit = if (options.was_passed) options.value else .{ .base = .{} };
    try InternalState.construct(instance, @"type", Members{ .base = given.base, .textFormats = .{ .items = given.textFormats orelse &.{} } });
}

pub fn call_getTextFormats(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .textFormats);
}
