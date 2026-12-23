//! Implementation for CloseEvent interface
//!
//! CloseEvent is dispatched when a WebSocket connection is closed.
//! Spec: https://websockets.spec.whatwg.org/#closeevent
//!
//! The CloseEvent interface represents an event sent when a WebSocket connection
//! is closed. This happens when the close() method is called or when the server
//! closes the connection.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const performance_timeline = @import("dom").performance_timeline;
const CloseEvent = interfaces.CloseEvent;

pub const State = CloseEvent.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for CloseEvent implementation
/// CloseEvent is simple - all data is in the State struct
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
    // Clean up reason string if allocated
    const state = instance.getState(State);
    if (state.own.reason.len > 0) {
        instance.ctx.allocator.free(state.own.reason);
        state.own.reason = "";
    }

    // Call parent Event deinit to clean up base class resources (including state.base.own.type)
    interfaces.Event.deinit(instance);
}

/// Constructor implementation
/// Spec: https://websockets.spec.whatwg.org/#dom-closeevent-closeevent
///
/// The CloseEvent(type, eventInitDict) constructor steps are:
/// 1. Set wasClean, code, and reason from eventInitDict (with defaults)
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.CloseEventInit)) !void {
    const ctx = instance.ctx;
    // Get state
    const state = instance.getState(State);

    // Initialize base Event attributes (Event fields are in state.base.own)

    state.base.own.type = try @"type".clone(ctx.allocator);

    // Get init dict values with defaults per spec
    if (eventInitDict.was_passed) {
        const init_dict = eventInitDict.value;

        // Event properties from base EventInit
        state.base.own.bubbles = init_dict.base.bubbles orelse false;
        state.base.own.cancelable = init_dict.base.cancelable orelse false;
        state.base.own.composed = init_dict.base.composed orelse false;

        // CloseEvent-specific properties (in state.own)
        state.own.wasClean = init_dict.wasClean orelse false;
        state.own.code = init_dict.code orelse 0;
        // The dictionary's string is freed by the binding once the constructor
        // returns (freeConvertedArg), so the event keeps its own copy - reading
        // the borrowed slice later was a memcpy from freed memory in
        // websockets/interfaces/CloseEvent/constructor.html.
        state.own.reason = if (init_dict.reason) |r|
            (if (r.len > 0) try ctx.allocator.dupe(u8, r) else "")
        else
            "";
    } else {
        // Defaults per spec
        state.base.own.bubbles = false;
        state.base.own.cancelable = false;
        state.base.own.composed = false;
        state.own.wasClean = false;
        state.own.code = 0;
        state.own.reason = "";
    }

    // Initialize other Event state
    state.base.own.cancelBubble = false;
    state.base.own.returnValue = true;
    state.base.own.defaultPrevented = false;

    // Create the INHERITED Event internal state and set the initialized flag.
    // Without it dispatchEvent throws InvalidStateError, so the event can be
    // constructed but never dispatched. Same thing MouseEvent does by hand.
    try @import("dom").event_construction.initializeEventState(instance);
}

/// reason: what the event was initialized to. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_reason(state: *const State) []const u8 {
    return state.own.reason;
}

// =============================================================================
// Factory function for creating CloseEvent from WebSocket code
// =============================================================================

/// Create a CloseEvent for internal use (not from constructor)
pub fn createCloseEvent(
    allocator: std.mem.Allocator,
    ctx: runtime.Context,
    was_clean: bool,
    code: u16,
    reason: []const u8,
) !*runtime.Instance {
    const instance = try init(allocator, State, &CloseEvent.vtable, ctx);
    errdefer deinit(instance);

    const state = instance.getState(State);

    // Set event type to "close" (Event fields in state.base.own)
    state.base.own.type = try allocator.dupe(u8, "close");
    // DOM inner event creation step 3 applies to native event creation too.
    state.base.own.timeStamp = performance_timeline.now(instance.ctx) orelse 0;

    // Event doesn't bubble and isn't cancelable
    state.base.own.bubbles = false;
    state.base.own.cancelable = false;
    state.base.own.composed = false;
    state.base.own.cancelBubble = false;
    state.base.own.returnValue = true;
    state.base.own.defaultPrevented = false;

    // CloseEvent-specific (in state.own)
    state.own.wasClean = was_clean;
    state.own.code = code;
    // Copy reason to allocator for ownership
    // Same allocator deinit frees with.
    state.own.reason = if (reason.len > 0) try ctx.allocator.dupe(u8, reason) else "";

    return instance;
}
