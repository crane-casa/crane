//! Implementation for Sensor interface
//!
//! https://w3c.github.io/sensors/#the-sensor-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const sensors = @import("html").sensors;
const Sensor = interfaces.Sensor;

pub const State = Sensor.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = sensors.Slots;

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    sensors.Own.createFor(Made, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    sensors.Own.remove(instance);
}

/// spec: 7.1.4: "If this.[[state]] is "activated", return true. Otherwise, return false", and no sensor is one that is connected (html.sensors).
pub fn get_activated(instance: *runtime.Instance) anyerror!bool {
    _ = instance;
    return false;
}

/// spec: 7.1.5 and 8.13: a sensor that is not activated has no reading.
pub fn get_hasReading(instance: *runtime.Instance) anyerror!bool {
    _ = instance;
    return false;
}

/// spec: 7.1.6: "If unsafeTimestamp is null, return null", as it is of a sensor that is not activated (8.13).
pub fn get_timestamp(instance: *runtime.Instance) anyerror!?typedefs.DOMHighResTimeStamp {
    _ = instance;
    return null;
}

pub fn call_start(instance: *runtime.Instance) anyerror!void {
    return sensors.start(instance);
}

pub fn call_stop(instance: *runtime.Instance) anyerror!void {
    return sensors.stop(instance);
}

/// Getter for onreading
pub fn get_onreading(instance: *runtime.Instance) anyerror!typedefs.EventHandler {
    _ = instance;
    return error.NotImplemented;
}

/// Getter for onactivate
pub fn get_onactivate(instance: *runtime.Instance) anyerror!typedefs.EventHandler {
    _ = instance;
    return error.NotImplemented;
}

/// Getter for onerror
pub fn get_onerror(instance: *runtime.Instance) anyerror!typedefs.EventHandler {
    _ = instance;
    return error.NotImplemented;
}

/// Setter for onreading
pub fn set_onreading(instance: *runtime.Instance, value: typedefs.EventHandler) anyerror!void {
    _ = instance;
    _ = value;
    return error.NotImplemented;
}

/// Setter for onactivate
pub fn set_onactivate(instance: *runtime.Instance, value: typedefs.EventHandler) anyerror!void {
    _ = instance;
    _ = value;
    return error.NotImplemented;
}

/// Setter for onerror
pub fn set_onerror(instance: *runtime.Instance, value: typedefs.EventHandler) anyerror!void {
    _ = instance;
    _ = value;
    return error.NotImplemented;
}
