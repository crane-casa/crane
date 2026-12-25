//! Implementation for AbsoluteOrientationSensor interface
//!
//! https://w3c.github.io/orientation-sensor/#absoluteorientationsensor-interface

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const sensors = @import("html").sensors;
const AbsoluteOrientationSensor = interfaces.AbsoluteOrientationSensor;

pub const State = AbsoluteOrientationSensor.State;

/// What it is and does is every sensor's (html.sensors).
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

pub fn call_constructor(instance: *runtime.Instance, _: webidl.Opt(dictionaries.OrientationSensorOptions)) !void {
    return sensors.construct(instance, &.{ .accelerometer, .gyroscope, .magnetometer });
}
