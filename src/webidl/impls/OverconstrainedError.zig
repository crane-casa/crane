//! Implementation for OverconstrainedError interface
//!
//! https://w3c.github.io/mediacapture-main/#overconstrainederror-interface

const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const OverconstrainedError = interfaces.OverconstrainedError;

pub const State = OverconstrainedError.State;

const Attributes = struct { constraint: runtime.DOMString };
pub const InternalState = dom.dictionary_event.DictionaryObject(OverconstrainedError, Attributes);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The constructor's steps: "set e's constraint attribute to constraint, invoke the DOMException constructor of e with the message argument set to
/// message and the name argument set to "OverconstrainedError"". No legacy code has the name: `code` is 0.
pub fn call_constructor(instance: *runtime.Instance, constraint: runtime.DOMString, message: webidl.Opt(runtime.DOMString)) !void {
    try dom.dom_exceptions.initialize(instance, "OverconstrainedError", if (message.was_passed) message.value.asSlice() else "");
    try InternalState.keep(instance, Attributes{ .constraint = constraint });
}

pub fn get_constraint(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return InternalState.get(instance, .constraint);
}
