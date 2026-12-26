//! Implementation for OrientationSensor interface
//!
//! https://w3c.github.io/orientation-sensor/#orientationsensor-interface

const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const text = runtime.exception_text;
const OrientationSensor = interfaces.OrientationSensor;

pub const State = OrientationSensor.State;

/// What it is and does is every sensor's (html.sensors).
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// spec: "The result of invoking get value from latest reading" (Generic Sensor API 8.13): null for a sensor that is not activated, and none is (html.sensors).
pub fn get_quaternion(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    _ = instance;
    return null;
}

/// Orientation Sensor 5.1.2, `populateMatrix(targetMatrix)`.
pub fn call_populateMatrix(instance: *runtime.Instance, targetMatrix: typedefs.RotationMatrixType) anyerror!void {
    // 2. "If targetMatrix is of type Float32Array or Float64Array with a size less than sixteen, throw a TypeError exception and abort these steps."
    const room: usize = switch (targetMatrix) {
        .float32array => |array| lengthOf(instance.ctx, array, 4),
        .float64array => |array| lengthOf(instance.ctx, array, 8),
        .dommatrix => 16,
    };
    if (room < 16) return text.fail(error.TypeError, "The array has room for fewer than 16 numbers.");
    // 3-4. "Let quaternion be the result of invoking get value from latest reading. If quaternion is null, throw a NotReadableError."
    return text.fail(error.NotReadableError, "The sensor has no reading.");
}

fn lengthOf(realm: runtime.Context, array: runtime.JSValue, size: usize) usize {
    return (engine.describeArrayBufferView(realm, array) orelse return 0).byte_length / size;
}
