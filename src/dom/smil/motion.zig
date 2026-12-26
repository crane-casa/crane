//! Where an `animateMotion` puts its target: SVG Animations 2 2.15 and SMIL Animation 4.3.
//!
//! The motion is along a path, whichever of its attributes say so: "the mpath element overrides the path attribute, which overrides
//! values, which overrides from, by and to". The points of the last four are joined by lines (Gecko's SVGMotionSMILAnimationFunction does
//! it so; Blink's SVGAnimateMotionElement has two ways, and rotates along the first only since 2026). So one way of going along a path is
//! here for all of them: with a constant speed (`paced`, which is a motion's calcMode where none is written), from point to point, or as
//! `keyPoints` has it.
//!
//! What it gives is a matrix: a translation to the point, and after it the rotation that `rotate` asks for. It is no value of the
//! `transform` property but is "applied on top of any transformations due to the target element's transform property", so whoever places
//! the element multiplies the two (dom.svg_geometry).
//!
//! Nothing here touches a node: the path that an `mpath` names, and what a length with a unit is, are the caller's to find.

const std = @import("std");
const animation_function = @import("animation_function.zig");
const canvas_path = @import("../canvas_path.zig");
const path_length = @import("../path_length.zig");
const svg_values = @import("../svg_values.zig");

const Allocator = std.mem.Allocator;
const Command = canvas_path.Command;
const Matrix = canvas_path.Transform;
const Point = canvas_path.Point;
const Spec = animation_function.Spec;

/// What the motion's attributes say. All of it is BORROWED.
pub const Attributes = struct {
    /// Those that every animation element has.
    spec: Spec,
    key_points: ?[]const u8 = null,
    rotate: ?[]const u8 = null,
    /// The outline of the element that an `mpath` names, or that of the `path` attribute.
    path: ?[]const Command = null,
    simple_duration_indefinite: bool = false,
};

/// Where the motion is in time.
pub const Moment = struct {
    /// The part of the simple duration that is over, and how many times it was over before.
    fraction: f64,
    repeat: u32,
};

/// The matrix of `motion` at `moment`, where `below` is that of the motions of lower priority. Null where it has no effect: a value that is
/// not legal has none for the whole of it (SMIL Animation 3.2.2). `lengths` turns a length into user units: `x(Length) f64`, `y(Length) f64`.
pub fn matrixAt(allocator: Allocator, motion: Attributes, lengths: anytype, moment: Moment, below: Matrix) Allocator.Error!?Matrix {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const memory = arena.allocator();

    const mode: animation_function.Mode = if (motion.path != null) .values else animation_function.modeOf(motion.spec);
    const commands = motion.path orelse (try joined(memory, motion.spec, mode, lengths, below)) orelse return null;
    const stops = try path_length.stopsOf(memory, commands);
    if (stops.len == 0) return null;

    // "Distance calculations use the user agent's distance along the path algorithm. [...] If a list of keyPoints is specified, there must
    // be exactly as many values in the keyPoints list as in the keyTimes list."
    var key_points: std.ArrayListUnmanaged(f64) = .empty;
    if (motion.key_points) |text| {
        if (!try animation_function.parseNumberList(memory, text, &key_points)) return null;
        for (key_points.items) |point| if (!(point >= 0 and point <= 1)) return null;
        if (motion.spec.key_times == null) return null;
    }
    var spec = motion.spec;
    const written = std.meta.stringToEnum(animation_function.CalcMode, spec.calc_mode orelse "");
    // "Specifies the progress along the motion path for each of the keyTimes specified values", in the calcMode that a motion has by itself
    // too, in which there would be no keyTimes.
    const paced = (written orelse .paced) == .paced and key_points.items.len == 0;
    spec.calc_mode = if (paced) "paced" else if ((written orelse .paced) == .paced) "linear" else spec.calc_mode;
    const function = (try animation_function.Function.init(memory, spec, .{
        .supports_addition = true,
        .simple_duration_indefinite = motion.simple_duration_indefinite,
        .value_count = if (key_points.items.len != 0) key_points.items.len else stops.len,
    })) orelse return null;

    const whole = stops[stops.len - 1].distance;
    const sample = function.sample(moment.fraction, null);
    const track: Track = .{ .commands = commands, .stops = stops, .whole = whole, .key_points = key_points.items };
    var place = if (paced and moment.fraction < 1)
        track.at(moment.fraction * whole)
    else if (sample.from == sample.to or sample.t == 0)
        track.ofValue(sample.from)
    else
        track.at(track.distanceOf(sample.from) + (track.distanceOf(sample.to) - track.distanceOf(sample.from)) * sample.t);

    // accumulate="sum" (SMIL Animation 3.3.1): "Each iteration after the first must add in the last value of the previous iteration", which a
    // to-animation has none of. The way is no value, and is not added.
    if (function.accumulate and mode != .to and moment.repeat > 0) {
        const last = track.ofValue(function.keyframeCount() - 1).point;
        const times: f64 = @floatFromInt(moment.repeat);
        place.point.x += last.x * times;
        place.point.y += last.y * times;
    }

    const degrees = angleOf(motion.rotate, place.angle);
    // "Multiple animateMotion elements all simultaneously referencing the same target element can be additive with respect to each other"; a
    // by-animation is (SMIL Animation 3.3.6), and a to-animation goes from where the ones below it have the element.
    const adds = (function.additive or mode == .by) and mode != .to;
    const moved = (if (adds) below else Matrix.identity).translate(place.point.x, place.point.y);
    return if (degrees == 0) moved else moved.rotate(std.math.degreesToRadians(degrees));
}

/// A path that a target goes along, and the values that `keyTimes` are for: `keyPoints`, or the path's own points.
const Track = struct {
    commands: []const Command,
    stops: []const path_length.Stop,
    whole: f64,
    key_points: []const f64,

    fn distanceOf(self: Track, value: usize) f64 {
        return if (self.key_points.len != 0) self.key_points[value] * self.whole else self.stops[value].distance;
    }

    fn ofValue(self: Track, value: usize) path_length.Place {
        return if (self.key_points.len != 0) self.at(self.distanceOf(value)) else self.stops[value].place;
    }

    fn at(self: Track, distance: f64) path_length.Place {
        // At one of its points the path has the way that it goes from there, and the point itself to the last bit.
        var next = self.stops.len;
        while (next > 0) : (next -= 1) {
            const stop = self.stops[next - 1];
            if (stop.distance == distance) return stop.place;
            if (stop.distance < distance) break;
        }
        return path_length.placeAt(self.commands, distance) orelse self.stops[0].place;
    }
};

/// The points that `values`, or `from`, `to` and `by`, name, joined by lines. Null for one that is no point.
fn joined(memory: Allocator, spec: Spec, mode: animation_function.Mode, lengths: anytype, below: Matrix) Allocator.Error!?[]const Command {
    var points: std.ArrayListUnmanaged(Point) = .empty;
    switch (mode) {
        .none => return null,
        .values => {
            var texts = std.mem.splitScalar(u8, spec.values.?, ';');
            while (texts.next()) |text| {
                // "Remove the final value in values if it is the empty string" (2.10).
                if (texts.peek() == null and points.items.len != 0 and std.mem.trim(u8, text, " \t\r\n").len == 0) break;
                try points.append(memory, pointOf(text, lengths) orelse return null);
            }
        },
        .from_to => try points.appendSlice(memory, &.{ pointOf(spec.from.?, lengths) orelse return null, pointOf(spec.to.?, lengths) orelse return null }),
        // "The animation starts with the base value", which is that of the motions below it, if there are any.
        .to => try points.appendSlice(memory, &.{ .{ .x = below.e, .y = below.f }, pointOf(spec.to.?, lengths) orelse return null }),
        .from_by, .by => {
            const from: Point = if (mode == .by) .{ .x = 0, .y = 0 } else pointOf(spec.from.?, lengths) orelse return null;
            const by = pointOf(spec.by.?, lengths) orelse return null;
            try points.appendSlice(memory, &.{ from, .{ .x = from.x + by.x, .y = from.y + by.y } });
        },
    }
    const commands = try memory.alloc(Command, points.items.len);
    for (points.items, commands, 0..) |point, *command, i| command.* = if (i == 0) .{ .move = point } else .{ .line = point };
    return commands;
}

/// "x, y coordinate pairs, with a single comma and/or white space separating the x coordinate from the y coordinate", each a length: a per
/// cent is none.
fn pointOf(text: []const u8, lengths: anytype) ?Point {
    var scanner: svg_values.Scanner = .init(text);
    scanner.skipWhitespace();
    const x = svg_values.lengthAt(&scanner) orelse return null;
    if (!scanner.skipCommaWhitespace()) return null;
    const y = svg_values.lengthAt(&scanner) orelse return null;
    if (!scanner.onlyWhitespaceLeft() or x.unit == .percentage or y.unit == .percentage) return null;
    return .{ .x = lengths.x(x), .y = lengths.y(y) };
}

/// The angle that `rotate` asks for where the path goes `along`, both in degrees: a number of its own, that of the path for `auto`, or half
/// a turn more. Anything else is as if it were not there, and that is 0.
fn angleOf(rotate: ?[]const u8, along: f64) f64 {
    const text = rotate orelse return 0;
    if (std.mem.eql(u8, text, "auto")) return along;
    if (std.mem.eql(u8, text, "auto-reverse")) return along + 180;
    return svg_values.parseNumber(text) orelse 0;
}
