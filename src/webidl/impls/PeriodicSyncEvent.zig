//! Implementation for PeriodicSyncEvent interface
//!
//! https://wicg.github.io/periodic-background-sync/#periodicsync-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const PeriodicSyncEvent = @import("interfaces").PeriodicSyncEvent;

pub const State = PeriodicSyncEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PeriodicSyncEvent, dictionaries.PeriodicSyncEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.PeriodicSyncEventInit) !void {
    try InternalState.construct(instance, @"type", init_data);
}

pub fn get_tag(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .tag);
}
