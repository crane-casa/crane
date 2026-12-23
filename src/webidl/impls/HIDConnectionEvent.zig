//! Implementation for HIDConnectionEvent interface
//!
//! https://wicg.github.io/webhid/#hidconnectionevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const HIDConnectionEvent = @import("interfaces").HIDConnectionEvent;

pub const State = HIDConnectionEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(HIDConnectionEvent, dictionaries.HIDConnectionEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.HIDConnectionEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_device(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .device);
}
