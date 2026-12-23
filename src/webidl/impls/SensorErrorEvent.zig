//! Implementation for SensorErrorEvent interface
//!
//! https://w3c.github.io/sensors/#the-sensor-error-event-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const SensorErrorEvent = @import("interfaces").SensorErrorEvent;

pub const State = SensorErrorEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SensorErrorEvent, dictionaries.SensorErrorEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, errorEventInitDict: dictionaries.SensorErrorEventInit) !void {
    try InternalState.construct(instance, @"type", errorEventInitDict);
}

pub fn get_error(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .@"error");
}
