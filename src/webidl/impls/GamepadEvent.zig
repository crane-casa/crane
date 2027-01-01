//! GamepadEvent's inherited Event construction.
//! Spec: https://w3c.github.io/gamepad/#gamepadevent-interface

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const dom = @import("dom");
const event_construction = dom.event_construction;
const GamepadEvent = interfaces.GamepadEvent;

pub const State = GamepadEvent.State;

pub const ImplError = error{OutOfMemory};

/// The Gamepad that the event is about, which it keeps: made for an event that has one.
pub const InternalState = struct {
    gamepad: dom.same_object.Link,
    edge: dom.same_object.Traced = .{ .slot = .{ .name = "gamepad" } },
};

/// Borrowed constructor inputs carried through the generated chain.
pub const construction_args = .{ "gamepad_event_type", "gamepad_event_init" };

/// DOM constructor steps 1-2: initialize Event through its owner's hook.
/// The generated parent chain creates Event's part and owns its teardown.
pub fn initOwn(
    instance: *runtime.Instance,
    allocator: std.mem.Allocator,
    comptime StateType: type,
    args: anytype,
) !void {
    _ = allocator;
    _ = StateType;
    if (@hasField(@TypeOf(args), "gamepad_event_type")) {
        const dictionary: dictionaries.GamepadEventInit = if (@hasField(@TypeOf(args), "gamepad_event_init")) args.gamepad_event_init else .{ .base = .{} };
        // Inner event creation steps 2-4: initialized flag, relative high
        // resolution timestamp, and EventInit members. Constructor step 2
        // copies the type. WebKit's GamepadEvent constructors likewise
        // delegate inherited state to Event.
        try event_construction.innerEventCreationSteps(instance, args.gamepad_event_type, event_construction.eventInitFrom(dictionary.base));
        // Step 4, the dictionary's own member.
        const gamepad = dictionary.gamepad orelse return;
        const internal = try runtime.arenaOf(instance).create(InternalState);
        errdefer runtime.arenaOf(instance).destroy(InternalState, internal);
        internal.* = .{ .gamepad = .to(gamepad) };
        try internal.edge.hold(instance, gamepad);
        instance.getState(State).own._internal = internal;
    }
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    internal.edge.release(instance);
    runtime.arenaOf(instance).destroy(InternalState, internal);
}

/// DOM Event constructor steps 1-3, using GamepadEvent as the interface.
pub fn call_constructor(ctx: runtime.Context, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.GamepadEventInit)) !*runtime.Instance {
    return GamepadEvent.initWith(ctx.allocator, ctx, .{
        .gamepad_event_type = @"type",
        .gamepad_event_init = eventInitDict.getOrDefault(.{ .base = .{} }),
    });
}

/// Getter for gamepad: null for an event that was given none (specs/supplementary/gamepad-event.idl).
pub fn get_gamepad(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = (instance.stateAs(State) orelse return null).own._internal orelse return null;
    return if (internal.gamepad.isLive()) internal.gamepad.instance else null;
}
