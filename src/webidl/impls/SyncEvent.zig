//! Implementation for SyncEvent interface
//!
//! https://wicg.github.io/background-sync/spec/#sync-event

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const SyncEvent = @import("interfaces").SyncEvent;

pub const State = SyncEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SyncEvent, dictionaries.SyncEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, init_data: dictionaries.SyncEventInit) !void {
    try InternalState.construct(instance, @"type", init_data);
}

pub fn get_tag(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .tag);
}

pub fn get_lastChance(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .lastChance);
}
