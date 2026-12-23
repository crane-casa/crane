//! Implementation for PaymentRequestUpdateEvent interface
//!
//! https://w3c.github.io/payment-request/#paymentrequestupdateevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;
const PaymentRequestUpdateEvent = @import("interfaces").PaymentRequestUpdateEvent;

pub const State = PaymentRequestUpdateEvent.State;
pub const InternalState = struct {};

/// PaymentRequestUpdateEventInit adds nothing to EventInit. The constructor's own step, [[waitForUpdate]] = false, is
/// updateWith()'s, which is not written yet.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PaymentRequestUpdateEventInit)) !void {
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(if (eventInitDict.was_passed) eventInitDict.value.base else dictionaries.EventInit{}));
}

/// Operation: updateWith
pub fn call_updateWith(instance: *runtime.Instance, detailsPromise: runtime.JSValue) anyerror!void {
    _ = instance;
    _ = detailsPromise;
    return error.NotImplemented;
}
