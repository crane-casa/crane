//! Implementation for GPUUncapturedErrorEvent interface
//!
//! https://gpuweb.github.io/gpuweb/#gpuuncapturederrorevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const GPUUncapturedErrorEvent = @import("interfaces").GPUUncapturedErrorEvent;

pub const State = GPUUncapturedErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(GPUUncapturedErrorEvent, dictionaries.GPUUncapturedErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, gpuUncapturedErrorEventInitDict: dictionaries.GPUUncapturedErrorEventInit) !void {
    try InternalState.construct(instance, @"type", gpuUncapturedErrorEventInitDict);
}

pub fn get_error(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .@"error");
}
