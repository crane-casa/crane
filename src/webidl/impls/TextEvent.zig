//! Implementation for TextEvent interface: the legacy event of text that the
//! user puts in (html/text_input_event.zig fires it).
//!
//! Spec: https://w3c.github.io/uievents/#legacy-textevent-events
//!
//! ```idl
//! [Exposed=Window]
//! interface TextEvent : UIEvent {
//!   readonly attribute DOMString data;
//!   undefined initTextEvent(DOMString type, optional boolean bubbles = false,
//!       optional boolean cancelable = false, optional Window? view = null,
//!       optional DOMString data = "undefined");
//! };
//! ```

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const TextEvent = interfaces.TextEvent;

pub const State = TextEvent.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    data: dom.KeptText = .{},

    /// runtime.VTable.ends_plainly: a short text is here.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{"data"});
        }
        return state._embedded.data.isInPlace();
    }
};

const Own = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// Construction: the UIEvent part is made (the generated chain); TextEvent's own state, whose data is the empty string ("initialize a
/// TextEvent" step 2).
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// Its text, where it is longer than the object has room for; the UIEvent part's end follows.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.data.deinit(instance.ctx.allocator);
    Own.remove(instance);
}

/// data: "must return the value it was initialized to". A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_data(state: *const State) []const u8 {
    return if (Own.ofState(state)) |internal| internal.data.slice() else "";
}

/// Operation: initTextEvent
/// Spec: https://w3c.github.io/uievents/event-algo.html#dom-textevent-inittextevent
pub fn call_initTextEvent(instance: *runtime.Instance, @"type": runtime.DOMString, bubbles: webidl.Opt(bool), cancelable: webidl.Opt(bool), view: webidl.Opt(?*runtime.Instance), data: webidl.Opt(runtime.DOMString)) anyerror!void {
    // Step 1: "If this's dispatch flag is set, then return."
    if (dom.event_construction.dispatchFlag(instance)) return;
    // Steps 2-5: "Initialize a UIEvent", with bubbles, cancelable and view.
    try interfaces.UIEvent.call_initUIEvent(instance, @"type", bubbles, cancelable, view, webidl.Opt(i32).notPassed());
    // Step 6: its data, "undefined" where none is given.
    const internal = getInternal(instance) orelse return;
    try internal.data.set(instance.ctx.allocator, if (data.was_passed) data.value.asSlice() else "undefined");
}
