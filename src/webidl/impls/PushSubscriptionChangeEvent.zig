//! Implementation for PushSubscriptionChangeEvent interface
//!
//! https://w3c.github.io/push-api/#the-pushsubscriptionchangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const PushSubscriptionChangeEvent = @import("interfaces").PushSubscriptionChangeEvent;

pub const State = PushSubscriptionChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PushSubscriptionChangeEvent, dictionaries.PushSubscriptionChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PushSubscriptionChangeEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_newSubscription(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .newSubscription);
}

pub fn get_oldSubscription(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .oldSubscription);
}
