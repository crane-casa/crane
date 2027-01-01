//! Pointer Events 4, 3.1.5 "Converting between tiltX / tiltY and altitudeAngle / azimuthAngle": for what the user does, of which a device says one pair, and for an event that a script
//! makes with one.

const std = @import("std");

/// Pointer Events 3.1.5 tilt2spherical: (altitudeAngle, azimuthAngle).
pub fn toSpherical(tilt_x: f64, tilt_y: f64) [2]f64 {
    const deg = std.math.pi / 180.0;
    const x = tilt_x * deg;
    const y = tilt_y * deg;
    var azimuth: f64 = 0;
    if (tilt_x == 0) {
        if (tilt_y > 0) azimuth = std.math.pi / 2.0 else if (tilt_y < 0) azimuth = 3.0 * std.math.pi / 2.0;
    } else if (tilt_y == 0) {
        if (tilt_x < 0) azimuth = std.math.pi;
    } else if (@abs(tilt_x) == 90 or @abs(tilt_y) == 90) {
        azimuth = 0;
    } else {
        azimuth = std.math.atan2(@tan(y), @tan(x));
        if (azimuth < 0) azimuth += 2.0 * std.math.pi;
    }
    var altitude: f64 = 0;
    if (@abs(tilt_x) == 90 or @abs(tilt_y) == 90) {
        altitude = 0;
    } else if (tilt_x == 0) {
        altitude = std.math.pi / 2.0 - @abs(y);
    } else if (tilt_y == 0) {
        altitude = std.math.pi / 2.0 - @abs(x);
    } else {
        altitude = std.math.atan(1.0 / @sqrt(std.math.pow(f64, @tan(x), 2) + std.math.pow(f64, @tan(y), 2)));
    }
    return .{ altitude, azimuth };
}

/// Pointer Events 3.1.5 spherical2tilt, rounded with Math.round: (tiltX,
/// tiltY).
pub fn toTilt(altitude: f64, azimuth: f64) [2]i32 {
    const pi = std.math.pi;
    var x: f64 = 0;
    var y: f64 = 0;
    if (altitude == 0) {
        if (azimuth == 0 or azimuth == 2 * pi) x = pi / 2.0;
        if (azimuth == pi / 2.0) y = pi / 2.0;
        if (azimuth == pi) x = -pi / 2.0;
        if (azimuth == 3 * pi / 2.0) y = -pi / 2.0;
        if (azimuth > 0 and azimuth < pi / 2.0) {
            x = pi / 2.0;
            y = pi / 2.0;
        }
        if (azimuth > pi / 2.0 and azimuth < pi) {
            x = -pi / 2.0;
            y = pi / 2.0;
        }
        if (azimuth > pi and azimuth < 3 * pi / 2.0) {
            x = -pi / 2.0;
            y = -pi / 2.0;
        }
        if (azimuth > 3 * pi / 2.0 and azimuth < 2 * pi) {
            x = pi / 2.0;
            y = -pi / 2.0;
        }
    } else {
        const tan_alt = @tan(altitude);
        x = std.math.atan(@cos(azimuth) / tan_alt);
        y = std.math.atan(@sin(azimuth) / tan_alt);
    }
    const to_deg = 180.0 / pi;
    // Math.round: halves round towards +Infinity.
    return .{ @intFromFloat(@floor(x * to_deg + 0.5)), @intFromFloat(@floor(y * to_deg + 0.5)) };
}
