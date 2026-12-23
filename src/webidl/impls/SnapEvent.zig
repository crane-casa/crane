//! Implementation for SnapEvent interface
//!
//! https://drafts.csswg.org/css-scroll-snap-2/#snapevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const SnapEvent = @import("interfaces").SnapEvent;

pub const State = SnapEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(SnapEvent, dictionaries.SnapEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.SnapEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_snapTargetBlock(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .snapTargetBlock);
}

pub fn get_snapTargetInline(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .snapTargetInline);
}
