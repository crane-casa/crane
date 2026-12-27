//! Implementation for ProximitySensor interface
//!
//! https://w3c.github.io/proximity/#proximity-sensor-interface

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const sensors = @import("html").sensors;
const ProximitySensor = interfaces.ProximitySensor;

pub const State = ProximitySensor.State;

/// What it is and does is every sensor's (html.sensors).
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

pub fn call_constructor(instance: *runtime.Instance, _: webidl.Opt(dictionaries.SensorOptions)) !void {
    // The policy has no feature for it that Crane knows (its text calls it "proximity-sensor", which no browser has).
    return sensors.construct(instance, &.{});
}

// spec: "The result of invoking get value from latest reading" (Generic Sensor API 8.13): null for a sensor that is not activated, and none is (html.sensors).
pub fn get_distance(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}

// spec: as `distance`.
pub fn get_max(instance: *runtime.Instance) anyerror!?f64 {
    _ = instance;
    return null;
}

// spec: as `distance`.
pub fn get_near(instance: *runtime.Instance) anyerror!?bool {
    _ = instance;
    return null;
}
