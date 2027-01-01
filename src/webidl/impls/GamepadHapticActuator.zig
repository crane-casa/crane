//! GamepadHapticActuator (specs/w3c/gamepad.md, "GamepadHapticActuator Interface"): the motors of a gamepad. The steps are html.gamepads'.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const gamepads = @import("html").gamepads;
const GamepadHapticActuator = interfaces.GamepadHapticActuator;

pub const State = GamepadHapticActuator.State;

pub const ImplError = error{ NotImplemented, InvalidStateError };

/// The internal slots.
pub const InternalState = gamepads.Actuator;

/// The slots, which the actuator owns from here.
pub const construction_args = .{"actuator"};

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = .{ allocator, StateType };
    if (@hasField(@TypeOf(args), "actuator")) instance.getState(State).own._internal = args.actuator;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const actuator = state.own._internal orelse return;
    state.own._internal = null;
    actuator.deinit();
}

fn slots(instance: *runtime.Instance) ImplError!*InternalState {
    return (instance.stateAs(State) orelse return error.InvalidStateError).own._internal orelse error.InvalidStateError;
}

/// "Return this.[[effects]]."
pub fn get_effects(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try slots(instance)).effectsArray(instance);
}

/// Operation: playEffect
pub fn call_playEffect(instance: *runtime.Instance, @"type": enums.GamepadHapticEffectType, params: webidl.Opt(dictionaries.GamepadEffectParameters)) anyerror!runtime.JSValue {
    return gamepads.playEffect(instance, try slots(instance), switch (@"type") {
        ._dual_rumble_ => .dual_rumble,
        ._trigger_rumble_ => .trigger_rumble,
    }, params.getOrDefault(.{}));
}

/// Operation: reset
pub fn call_reset(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return gamepads.reset(instance);
}

/// Operation: pulse, of the Gamepad Extensions draft: Firefox alone has it, and takes it out.
pub fn call_pulse(instance: *runtime.Instance, value: f64, duration: f64) anyerror!runtime.JSValue {
    _ = instance;
    _ = value;
    _ = duration;
    return error.NotImplemented;
}
