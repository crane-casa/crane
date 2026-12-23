//! Implementation for InstallResultEvent interface
//!
//! https://github.com/WICG/install-element

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const InstallResultEvent = @import("interfaces").InstallResultEvent;

pub const State = InstallResultEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(InstallResultEvent, dictionaries.InstallResultEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.InstallResultEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_result(instance: *runtime.Instance) anyerror!enums.InstallResult {
    return InternalState.get(instance, .result);
}
