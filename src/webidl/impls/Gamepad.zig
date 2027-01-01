//! Gamepad (specs/w3c/gamepad.md, "Gamepad Interface"). What changes its values, and who makes one, is html.gamepads.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const gamepads = @import("html").gamepads;
const Gamepad = interfaces.Gamepad;

pub const State = Gamepad.State;

pub const ImplError = error{ NotImplemented, InvalidStateError };

/// The internal slots.
pub const InternalState = gamepads.Pad;

/// The slots, which the Gamepad owns from here.
pub const construction_args = .{"pad"};

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = .{ allocator, StateType };
    if (@hasField(@TypeOf(args), "pad")) instance.getState(State).own._internal = args.pad;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const pad = state.own._internal orelse return;
    state.own._internal = null;
    pad.deinit();
}

fn slots(instance: *runtime.Instance) ImplError!*InternalState {
    return (instance.stateAs(State) orelse return error.InvalidStateError).own._internal orelse error.InvalidStateError;
}

/// Getter for id.
pub fn get_id(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initDupe(instance.ctx.allocator, (try slots(instance)).id());
}

/// Getter for index.
pub fn get_index(instance: *runtime.Instance) anyerror!i32 {
    return (try slots(instance)).index;
}

/// "Return this.[[connected]]."
pub fn get_connected(instance: *runtime.Instance) anyerror!bool {
    return (try slots(instance)).connected;
}

/// "Return this.[[timestamp]]."
pub fn get_timestamp(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return (try slots(instance)).timestamp;
}

/// Getter for mapping: "select a mapping", whose answer the pad's provider has.
pub fn get_mapping(instance: *runtime.Instance) anyerror!enums.GamepadMappingType {
    return switch ((try slots(instance)).state.mapping) {
        .none => .__,
        .standard => ._standard_,
    };
}

/// "Return this.[[axes]]."
pub fn get_axes(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try slots(instance)).axesArray(instance);
}

/// "Return this.[[buttons]]."
pub fn get_buttons(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return (try slots(instance)).buttonsArray(instance);
}

/// Getter for touches: no browser has it. What a pad's touch surfaces say comes with its state (platform.GamepadState).
pub fn get_touches(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    return error.NotImplemented;
}

/// "Return this.[[vibrationActuator]]." Made at the first read; the generated getter keeps it.
pub fn get_vibrationActuator(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return gamepads.actuatorOf(instance, try slots(instance));
}

// What follows is of the Gamepad Extensions, a draft that is withdrawn: Firefox alone has it, and takes it out.

pub fn get_hand(instance: *runtime.Instance) anyerror!enums.GamepadHand {
    _ = instance;
    return error.NotImplemented;
}

pub fn get_hapticActuators(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    return error.NotImplemented;
}

// spec: null in `GamepadPose?` of Gamepad Extensions (specs/idl/gamepad-extensions.idl): no gamepad says where it is.
pub fn get_pose(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    _ = instance;
    return null;
}
