//! GamepadButton (specs/w3c/gamepad.md, "GamepadButton Interface"): a button of a Gamepad, which changes its values
//! (html.gamepads).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const gamepads = @import("html").gamepads;
const GamepadButton = interfaces.GamepadButton;

pub const State = GamepadButton.State;

pub const ImplError = error{InvalidStateError};

/// [[pressed]], [[touched]] and [[value]].
pub const InternalState = gamepads.Button;

/// The slots, which the GamepadButton owns from here.
pub const construction_args = .{"button"};

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = .{ allocator, StateType };
    if (@hasField(@TypeOf(args), "button")) instance.getState(State).own._internal = args.button;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const button = state.own._internal orelse return;
    state.own._internal = null;
    button.deinit();
}

fn slots(instance: *runtime.Instance) ImplError!*InternalState {
    return (instance.stateAs(State) orelse return error.InvalidStateError).own._internal orelse error.InvalidStateError;
}

/// "Return this.[[pressed]]."
pub fn get_pressed(instance: *runtime.Instance) anyerror!bool {
    return (try slots(instance)).state.pressed;
}

/// "Return this.[[touched]]."
pub fn get_touched(instance: *runtime.Instance) anyerror!bool {
    return (try slots(instance)).state.touched;
}

/// "Return this.[[value]]."
pub fn get_value(instance: *runtime.Instance) anyerror!f64 {
    return (try slots(instance)).state.value;
}
