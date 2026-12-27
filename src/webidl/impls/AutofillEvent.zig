//! Implementation for AutofillEvent interface
//!
//! https://wicg.github.io/autofill-event/#autofillevent

const runtime = @import("runtime");
const callbacks = @import("callbacks");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const AutofillEvent = @import("interfaces").AutofillEvent;

pub const State = AutofillEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(AutofillEvent, dictionaries.AutofillEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.AutofillEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_autofillValues(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return InternalState.get(instance, .autofillValues);
}

/// 3.1: null when "the user agent determines that refilling is not appropriate for this autofill operation". Crane fills no
/// form by itself, so there is no operation to ask for again, whatever allowRefill says.
/// not yet: #1465
pub fn get_refill(instance: *runtime.Instance) anyerror!?callbacks.RefillCallback {
    _ = instance;
    return null;
}
