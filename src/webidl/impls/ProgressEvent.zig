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

pub const State = ProgressEvent.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// ProgressEvent keeps nothing but its three attributes, which its State has: codegen writes their getters
/// (field_attributes.zig).
pub const InternalState = struct {};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // Call parent Event deinit to clean up base class resources (including state.base.own.type)
    interfaces.Event.deinit(instance);
}

/// Constructor implementation
///
/// Spec: https://xhr.spec.whatwg.org/#dom-progressevent-progressevent
///
/// The ProgressEvent(type, eventInitDict) constructor steps are:
/// 1. Set this's initialized flag via Event constructor
/// 2. Initialize inherited Event fields (type, bubbles, cancelable, composed)
/// 3. Set lengthComputable, loaded, total from eventInitDict
///
/// Note: ProgressEvent inherits from Event. We must initialize both inherited
/// Event fields AND ProgressEvent's own fields.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.ProgressEventInit)) !void {
    const ctx = instance.ctx;
    // Get state
    const state = instance.getState(State);

    // The event's own attributes, by eventInitDict where it was passed: whether the total size is known, how much was
    // transferred, and the total, 0 when it is not known.
    state.own.lengthComputable = if (eventInitDict.wasPassed()) eventInitDict.value.lengthComputable orelse false else false;
    state.own.loaded = if (eventInitDict.wasPassed()) eventInitDict.value.loaded orelse 0 else 0;
    state.own.total = if (eventInitDict.wasPassed()) eventInitDict.value.total orelse 0 else 0;

    // Initialize inherited Event fields
    // Clone the type string to ensure we own it

    state.base.own.type = try @"type".clone(ctx.allocator);

    // Get EventInit base values from ProgressEventInit
    const bubbles = if (eventInitDict.wasPassed()) eventInitDict.value.base.bubbles orelse false else false;
    const cancelable = if (eventInitDict.wasPassed()) eventInitDict.value.base.cancelable orelse false else false;
    const composed = if (eventInitDict.wasPassed()) eventInitDict.value.base.composed orelse false else false;

    state.base.own.bubbles = bubbles;
    state.base.own.cancelable = cancelable;
    state.base.own.composed = composed;

    // Initialize other Event attributes to defaults
    state.base.own.cancelBubble = false;
    state.base.own.returnValue = true; // !canceled_flag
    state.base.own.defaultPrevented = false;

    // Create the INHERITED Event internal state and set the initialized flag.
    // Without it dispatchEvent throws InvalidStateError, so the event can be
    // constructed but never dispatched. Same thing MouseEvent does by hand.
    try @import("dom").event_construction.initializeEventState(instance);
}
