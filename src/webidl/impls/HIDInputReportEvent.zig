//! Implementation for HIDInputReportEvent interface
//!
//! https://wicg.github.io/webhid/#hidinputreportevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const HIDInputReportEvent = @import("interfaces").HIDInputReportEvent;

pub const State = HIDInputReportEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(HIDInputReportEvent, dictionaries.HIDInputReportEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.HIDInputReportEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_device(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .device);
}

pub fn get_reportId(instance: *runtime.Instance) anyerror!u8 {
    return InternalState.get(instance, .reportId);
}

pub fn get_data(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .data);
}
