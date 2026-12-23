//! Implementation for CanMakePaymentEvent interface
//!
//! https://w3c.github.io/web-based-payment-handler/#the-canmakepaymentevent

const runtime = @import("runtime");
const event_construction = @import("dom").event_construction;
const CanMakePaymentEvent = @import("interfaces").CanMakePaymentEvent;

pub const State = CanMakePaymentEvent.State;
pub const InternalState = struct {};

/// The constructor takes a type alone, so its flags are EventInit's defaults. (Blink's takes a
/// CanMakePaymentEventInit too - modules/payments/can_make_payment_event.idl - whose flags WPT's
/// can-make-payment-event-constructor.https.serviceworker.js asks for.)
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString) !void {
    try event_construction.innerEventCreationSteps(instance, @"type", .{});
}

/// Operation: respondWith
pub fn call_respondWith(instance: *runtime.Instance, canMakePaymentResponse: runtime.JSValue) anyerror!void {
    _ = instance;
    _ = canMakePaymentResponse;
    return error.NotImplemented;
}
