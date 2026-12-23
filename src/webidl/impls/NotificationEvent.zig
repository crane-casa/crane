//! Implementation for NotificationEvent interface
//!
//! https://notifications.spec.whatwg.org/#notificationevent

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const dictionary_event = @import("dom").dictionary_event;
const NotificationEvent = @import("interfaces").NotificationEvent;

pub const State = NotificationEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(NotificationEvent, dictionaries.NotificationEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: dictionaries.NotificationEventInit) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_notification(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return InternalState.get(instance, .notification);
}

pub fn get_action(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .action);
}
