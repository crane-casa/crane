//! Implementation for AmbientLightSensor interface
//!
//! https://w3c.github.io/ambient-light/#ambient-light-sensor-interface

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const sensors = @import("html").sensors;
const AmbientLightSensor = interfaces.AmbientLightSensor;

pub const State = AmbientLightSensor.State;

/// What it is and does is every sensor's (html.sensors).
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

pub fn call_constructor(instance: *runtime.Instance, _: webidl.Opt(dictionaries.SensorOptions)) !void {
    return sensors.construct(instance, &.{.ambient_light_sensor});
}

// spec: "The result of invoking get value from latest reading" (Generic Sensor API 8.13): null for a sensor that is not activated, and none is (html.sensors).

pub fn get_illuminance(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}
