//! Implementation for IdentityCredentialError interface
//!
//! https://w3c-fedid.github.io/FedCM/#browser-api-identity-credential-error-interface

const dictionaries = @import("dictionaries");
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const IdentityCredentialError = interfaces.IdentityCredentialError;

pub const State = IdentityCredentialError.State;

/// [[Error]] and [[URL]], its dictionary's members (dom.dictionary_event).
pub const InternalState = dom.dictionary_event.DictionaryObject(IdentityCredentialError, dictionaries.IdentityCredentialErrorInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The constructor's steps: "set this's name to "IdentityCredentialError", set this's message to message", and the two from the dictionary, "" where it
/// has none. No legacy code has the name: `code` is 0.
pub fn call_constructor(instance: *runtime.Instance, message: webidl.Opt(runtime.DOMString), options: webidl.Opt(dictionaries.IdentityCredentialErrorInit)) !void {
    try dom.dom_exceptions.initialize(instance, "IdentityCredentialError", if (message.was_passed) message.value.asSlice() else "");
    try InternalState.keep(instance, options);
}

pub fn get_error(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return (try InternalState.get(instance, .@"error")) orelse .initEmpty();
}

pub fn get_url(instance: *runtime.Instance) anyerror!runtime.USVString {
    return (try InternalState.get(instance, .url)) orelse instance.ctx.allocator.dupe(u8, "");
}
