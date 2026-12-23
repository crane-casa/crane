//! Implementation for PaymentMethodChangeEvent interface
//!
//! https://w3c.github.io/payment-request/#paymentmethodchangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const PaymentMethodChangeEvent = @import("interfaces").PaymentMethodChangeEvent;

pub const State = PaymentMethodChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PaymentMethodChangeEvent, dictionaries.PaymentMethodChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PaymentMethodChangeEventInit)) !void {
    try InternalState.construct(instance, @"type", eventInitDict);
}

pub fn get_methodName(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .methodName);
}

pub fn get_methodDetails(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .methodDetails);
}
