//! Implementation for NavigationEvent interface
//!
//! https://drafts.csswg.org/css-nav-1/#navigationevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const NavigationEvent = @import("interfaces").NavigationEvent;

pub const State = NavigationEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(NavigationEvent, dictionaries.NavigationEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.NavigationEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

/// Not given, it is the first of the directions: the attribute has no null, and the text gives the member no default.
pub fn get_dir(instance: *runtime.Instance) anyerror!enums.SpatialNavigationDirection {
    return (try InternalState.get(instance, .dir)) orelse ._up_;
}

pub fn get_relatedTarget(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .relatedTarget);
}
