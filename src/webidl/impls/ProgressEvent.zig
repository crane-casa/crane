//! Implementation for ProgressEvent interface
//!
//! XMLHttpRequest Standard: https://xhr.spec.whatwg.org/#progressevent
//!
//! ProgressEvent extends Event with progress-related properties for tracking
//! async operations like file reading, XMLHttpRequest, and Fetch.
//!
//! Used by: FileReader, XMLHttpRequest, Fetch API

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const ProgressEvent = interfaces.ProgressEvent;
const Event = interfaces.Event;
const webidl = @import("webidl");
const event_construction = @import("dom").event_construction;

pub const State = ProgressEvent.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// ProgressEvent keeps nothing but its three attributes, which its State has: codegen writes their getters
/// (field_attributes.zig).
pub const InternalState = struct {
    /// Nothing to end (runtime.VTable.ends_plainly).
    pub const endsPlainly = runtime.HoldsNothing(&.{}).endsPlainly;
};

/// Constructor implementation
///
/// Spec: https://xhr.spec.whatwg.org/#dom-progressevent-progressevent
///
/// DOM "event constructing steps": Event's own (dom.event_construction) for the type and EventInit's members, then
/// lengthComputable, loaded and total from the dictionary, each its default where that has none.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.ProgressEventInit)) !void {
    const dict = event_construction.optionsOf(&eventInitDict);
    try event_construction.innerEventCreationSteps(instance, @"type", event_construction.eventInitFrom(&dict.base));
    const own = &instance.getState(State).own;
    own.lengthComputable = dict.lengthComputable orelse false;
    own.loaded = dict.loaded orelse 0;
    own.total = dict.total orelse 0;
}

/// `new ProgressEvent(type)`, answered from the call's own words (codegen direct_members.zig `constructors`).
pub fn direct_constructor(realm: runtime.Context, event_type: *const @import("dom").CallText) error{AskGeneric}!*runtime.Instance {
    return event_construction.startOfType(ProgressEvent, realm, event_type);
}
