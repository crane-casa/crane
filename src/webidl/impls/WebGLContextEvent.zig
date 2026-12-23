//! Implementation for WebGLContextEvent interface
//!
//! https://registry.khronos.org/webgl/specs/latest/1.0/#5.15

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const WebGLContextEvent = @import("interfaces").WebGLContextEvent;

pub const State = WebGLContextEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(WebGLContextEvent, dictionaries.WebGLContextEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInit: webidl.Opt(dictionaries.WebGLContextEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInit);
}

pub fn get_statusMessage(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .statusMessage);
}
