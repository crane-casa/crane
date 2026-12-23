//! Implementation for PaymentRequestEvent interface
//!
//! https://w3c.github.io/web-based-payment-handler/#the-paymentrequestevent

const runtime = @import("runtime");
const engine = @import("engine");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const PaymentRequestEvent = @import("interfaces").PaymentRequestEvent;

pub const State = PaymentRequestEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(PaymentRequestEvent, dictionaries.PaymentRequestEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// A member not given: the text gives none a default, and four of the attributes have no null. Blink's constructor
/// (modules/payments/payment_request_event.cc) answers with empty strings, empty arrays and an empty total, and so do these.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PaymentRequestEventInit)) !void {
    var given: dictionaries.PaymentRequestEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{ .base = .{} } };
    if (given.methodData == null) given.methodData = &.{};
    if (given.modifiers == null) given.modifiers = &.{};
    try InternalState.construct(instance, @"type", given);
}

pub fn get_topOrigin(instance: *runtime.Instance) anyerror!runtime.USVString {
    return (try InternalState.get(instance, .topOrigin)) orelse "";
}

pub fn get_paymentRequestOrigin(instance: *runtime.Instance) anyerror!runtime.USVString {
    return (try InternalState.get(instance, .paymentRequestOrigin)) orelse "";
}

pub fn get_paymentRequestId(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return (try InternalState.get(instance, .paymentRequestId)) orelse .initEmpty();
}

pub fn get_methodData(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try InternalState.get(instance, .methodData)) orelse error.InvalidStateError;
}

pub fn get_total(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try InternalState.get(instance, .total)) orelse (try engine.createDictionaryObject(instance.ctx, &.{})).take();
}

pub fn get_modifiers(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try InternalState.get(instance, .modifiers)) orelse error.InvalidStateError;
}

pub fn get_paymentOptions(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .paymentOptions);
}

pub fn get_shippingOptions(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    return InternalState.get(instance, .shippingOptions);
}

/// Operation: changePaymentMethod
pub fn call_changePaymentMethod(instance: *runtime.Instance, methodName: runtime.DOMString, methodDetails: webidl.Opt(?runtime.JSValue)) anyerror!runtime.JSValue {
    _ = instance;
    _ = methodName;
    _ = methodDetails;
    return error.NotImplemented;
}

/// Operation: respondWith
pub fn call_respondWith(instance: *runtime.Instance, handlerResponsePromise: runtime.JSValue) anyerror!void {
    _ = instance;
    _ = handlerResponsePromise;
    return error.NotImplemented;
}

/// Operation: openWindow
pub fn call_openWindow(instance: *runtime.Instance, url: runtime.USVString) anyerror!runtime.JSValue {
    _ = instance;
    _ = url;
    return error.NotImplemented;
}

/// Operation: changeShippingAddress
pub fn call_changeShippingAddress(instance: *runtime.Instance, shippingAddress: webidl.Opt(dictionaries.AddressInit)) anyerror!runtime.JSValue {
    _ = instance;
    _ = shippingAddress;
    return error.NotImplemented;
}

/// Operation: changeShippingOption
pub fn call_changeShippingOption(instance: *runtime.Instance, shippingOption: runtime.DOMString) anyerror!runtime.JSValue {
    _ = instance;
    _ = shippingOption;
    return error.NotImplemented;
}
