//! Implementation for DeviceMotionEventAcceleration interface
//!
//! https://w3c.github.io/deviceorientation/#devicemotioneventacceleration

const std = @import("std");
const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const DeviceMotionEventAcceleration = @import("interfaces").DeviceMotionEventAcceleration;

pub const State = DeviceMotionEventAcceleration.State;
/// What a DeviceMotionEvent makes it with: its three accelerations, in metres per second squared.
pub const construction_args = .{"values"};
pub const InternalState = struct {
    pub const embedded_in_state = true;
    values: dictionaries.DeviceMotionEventAccelerationInit,
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    Own.createFor(Made, instance).* = .{ .values = if (@hasField(@TypeOf(args), "values")) args.values else .{} };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    Own.remove(instance);
}

pub fn get_x(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.x else null;
}

pub fn get_y(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.y else null;
}

pub fn get_z(instance: *runtime.Instance) anyerror!?f64 {
    return if (Own.get(instance)) |own| own.values.z else null;
}
