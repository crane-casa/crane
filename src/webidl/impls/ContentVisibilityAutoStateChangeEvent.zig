//! Implementation for ContentVisibilityAutoStateChangeEvent interface
//!
//! https://drafts.csswg.org/css-contain-2/#content-visibility-auto-state-changed

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const ContentVisibilityAutoStateChangeEvent = @import("interfaces").ContentVisibilityAutoStateChangeEvent;

pub const State = ContentVisibilityAutoStateChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(ContentVisibilityAutoStateChangeEvent, dictionaries.ContentVisibilityAutoStateChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.ContentVisibilityAutoStateChangeEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_skipped(instance: *runtime.Instance) anyerror!bool {
    return InternalState.get(instance, .skipped);
}
