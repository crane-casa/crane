//! Implementation for DeviceMotionEventRotationRate interface
//!
//! https://w3c.github.io/deviceorientation/#devicemotioneventrotationrate

const std = @import("std");
const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const DeviceMotionEventRotationRate = @import("interfaces").DeviceMotionEventRotationRate;

pub const State = DeviceMotionEventRotationRate.State;
/// What a DeviceMotionEvent makes it with: its three rates, in degrees per second.
pub const construction_args = .{"values"};
pub const InternalState = struct {
    pub const embedded_in_state = true;
    values: dictionaries.DeviceMotionEventRotationRateInit,
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    Own.createFor(Made, instance).* = .{ .values = if (@hasField(@TypeOf(args), "values")) args.values else .{} };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    Own.remove(instance);
}

pub fn get_alpha(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.alpha else null;
}

pub fn get_beta(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.beta else null;
}

pub fn get_gamma(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.gamma else null;
}
