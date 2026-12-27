//! Implementation for Magnetometer interface
//!
//! https://w3c.github.io/magnetometer/#magnetometer-interface

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const sensors = @import("html").sensors;
const Magnetometer = interfaces.Magnetometer;

pub const State = Magnetometer.State;

/// What it is and does is every sensor's (html.sensors).
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

pub fn call_constructor(instance: *runtime.Instance, _: webidl.Opt(dictionaries.MagnetometerSensorOptions)) !void {
    return sensors.construct(instance, &.{.magnetometer});
}

// spec: "The result of invoking get value from latest reading" (Generic Sensor API 8.13): null for a sensor that is not activated, and none is (html.sensors).
pub fn get_x(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}

// spec: as `x`.
pub fn get_y(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}

// spec: as `x`.
pub fn get_z(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}
