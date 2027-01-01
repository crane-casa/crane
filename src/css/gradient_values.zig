//! CSS Images3 §§3.1–3.4 and Images4 §§3,8: typed gradient components.
//! The object owns syntax and computed values, never used stop fixup or pixels.
//! Design reference: WebKit CSSPropertyParserConsumer+Image.cpp's standard
//! gradient consumers; Q31/Q55/Q56/Q57 settle the browser differences.
const std = @import("std");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const math = @import("math_values.zig");
const tokens = @import("tokenizer.zig");
const angles = @import("image_angle.zig");
const positions = @import("position_values.zig");
const spaces = @import("color_spaces.zig");
const owned_room = @import("owned_room.zig");
const plain_values = @import("plain_values.zig");
const Scheme = @import("color_scheme.zig").Scheme;
const Allocator = std.mem.Allocator;
const Value = values.Value;
const Color = values.Color;

pub const Kind = enum { linear, radial, conic };
pub const Function = struct {
    kind: Kind,
    repeating: bool,
    /// `-webkit-linear-gradient()` and its kin (Compatibility 3.1), which many pages have still: the side is that where it begins, an angle is counted from the right side
    /// against the clock, a line into a corner runs from corner to corner, and the place of a radial one stands first.
    prefixed: bool = false,
};

pub fn function(token: tokens.Token) ?Function {
    if (token.token_type != .function) return null;
    inline for (.{ "linear", "radial", "conic" }) |kind| {
        if (tokens.nameEql(token.value, kind ++ "-gradient")) return .{ .kind = @field(Kind, kind), .repeating = false };
        if (tokens.nameEql(token.value, "repeating-" ++ kind ++ "-gradient")) return .{ .kind = @field(Kind, kind), .repeating = true };
    }
    inline for (.{ "linear", "radial" }) |kind| {
        if (tokens.nameEql(token.value, "-webkit-" ++ kind ++ "-gradient")) return .{ .kind = @field(Kind, kind), .repeating = false, .prefixed = true };
        if (tokens.nameEql(token.value, "-webkit-repeating-" ++ kind ++ "-gradient")) return .{ .kind = @field(Kind, kind), .repeating = true, .prefixed = true };
    }
    return null;
}

/// Literal angles need neither an expression allocation nor a fake longhand.
/// Other scalar values and calculations use the existing owned Value contract.
const Numeric = union(enum) {
    value: Value,
    angle: angles.Angle,

    fn retain(self: Numeric) void {
        if (self == .value) self.value.retain();
    }
    fn release(self: Numeric) void {
        if (self == .value) self.value.release();
    }
    fn eql(self: Numeric, other: Numeric) bool {
        if (std.meta.activeTag(self) != std.meta.activeTag(other)) return false;
        return switch (self) {
            .value => |value| value.eql(other.value),
            .angle => |angle| angle.number == other.angle.number and angle.unit == other.angle.unit,
        };
    }
    fn compute(self: Numeric, context: anytype) Allocator.Error!Numeric {
        return switch (self) {
            .value => |value| .{ .value = try context.length(value) },
            .angle => |angle| .{ .angle = .{ .number = angle.degrees(), .unit = .deg } },
        };
    }
    fn serialize(self: Numeric, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        return switch (self) {
            .value => |value| properties.serializeValue(.margin_left, value, out, allocator),
            .angle => |angle| angle.serialize(out, allocator),
        };
    }
    fn defaultAngle(self: Numeric, degrees: f64) bool {
        return switch (self) {
            .angle => |angle| angle.degrees() == degrees,
            .value => |value| if (value == .calculation) blk: {
                const number = value.calculation.computedNumber() orelse break :blk false;
                break :blk number.unit == .deg and number.value == degrees;
            } else false,
        };
    }
};

pub const Stop = struct {
    color: ?Color = null,
    offsets: [2]?Numeric = .{ null, null },

    fn retain(self: Stop) void {
        if (self.color) |color| color.retain();
        for (self.offsets) |offset| if (offset) |number| number.retain();
    }
    fn release(self: Stop) void {
        if (self.color) |color| color.release();
        for (self.offsets) |offset| if (offset) |number| number.release();
    }
};

/// The sides that the line runs to, whatever they were said as.
const Corner = struct {
    horizontal: ?enum { left, right } = null,
    vertical: ?enum { top, bottom } = null,

    /// The sides that it runs from.
    fn opposite(self: Corner) Corner {
        return .{
            .horizontal = if (self.horizontal) |side| (if (side == .left) .right else .left) else null,
            .vertical = if (self.vertical) |side| (if (side == .top) .bottom else .top) else null,
        };
    }

    fn serialize(self: Corner, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        if (self.horizontal) |side| try out.appendSlice(allocator, @tagName(side));
        if (self.vertical) |side| {
            if (self.horizontal != null) try out.append(allocator, ' ');
            try out.appendSlice(allocator, @tagName(side));
        }
    }
};
const Extent = enum { closest_side, closest_corner, farthest_side, farthest_corner };
pub const Method = struct { space: spaces.Space, hue: spaces.HueMethod = .shorter };
const Query = enum { metrics, tree, random };

pub const Gradient = struct {
    function: Function,
    /// Index0 is an angle; indices1/2 are radial radii.
    numbers: [3]?Numeric = .{ null, null, null },
    corner: ?Corner = null,
    circle: bool = false,
    extent: Extent = .farthest_corner,
    position: ?*positions.Position = null,
    method: ?Method = null,
    stops: []const Stop = &.{},
    computed: bool = false,
    legacy: bool = true,

    /// Borrowed input; each cloned field acquires its own reference.
    pub fn clone(self: Gradient, allocator: Allocator) Allocator.Error!Gradient {
        var result = self;
        result.stops = try allocator.dupe(Stop, self.stops);
        for (result.stops) |stop| stop.retain();
        for (result.numbers) |number| if (number) |value| value.retain();
        if (result.position) |position| position.ref();
        return result;
    }

    pub fn release(self: Gradient, allocator: Allocator) void {
        for (self.stops) |stop| stop.release();
        allocator.free(self.stops);
        for (self.numbers) |number| if (number) |value| value.release();
        if (self.position) |position| position.unref();
    }

    pub fn eql(self: Gradient, other: Gradient) bool {
        if (!std.meta.eql(self.function, other.function) or self.computed != other.computed or self.legacy != other.legacy or
            self.circle != other.circle or self.extent != other.extent or !std.meta.eql(self.corner, other.corner) or
            !std.meta.eql(self.method, other.method) or self.stops.len != other.stops.len) return false;
        for (self.numbers, other.numbers) |a, b| if (!numericEql(a, b)) return false;
        if (self.position) |position| {
            if (other.position == null or !position.eql(other.position.?)) return false;
        } else if (other.position != null) return false;
        for (self.stops, other.stops) |a, b| {
            if (a.color) |color| {
                if (b.color == null or !color.eql(b.color.?)) return false;
            } else if (b.color != null) return false;
            for (a.offsets, b.offsets) |x, y| if (!numericEql(x, y)) return false;
        }
        return true;
    }

    pub fn needsUnavailableMetrics(self: Gradient, geometry_length: bool) bool {
        return self.query(.metrics, geometry_length);
    }
    pub fn needsTreeCounts(self: Gradient) bool {
        return self.query(.tree, false);
    }
    pub fn needsRandomBase(self: Gradient) bool {
        return self.query(.random, false);
    }

    fn query(self: Gradient, comptime which: Query, geometry_length: bool) bool {
        for (self.numbers) |number| if (number) |value| if (queryNumeric(value, which, geometry_length)) return true;
        if (self.position) |position| {
            if (switch (which) {
                .metrics => position.needsUnavailableMetrics(geometry_length),
                .tree => position.needsTreeCounts(),
                .random => position.needsRandomBase(),
            }) return true;
        }
        for (self.stops) |stop| {
            if (stop.color) |color| {
                if (switch (which) {
                    .metrics => color.needsUnavailableMetrics(geometry_length),
                    .tree => color.needsTreeCounts(),
                    .random => color.needsRandomBase(),
                }) return true;
            }
            for (stop.offsets) |number| if (number) |value| if (queryNumeric(value, which, geometry_length)) return true;
        }
        return false;
    }

    /// Ask the Color owner whether any stop depends on currentcolor.
    pub fn containsCurrentColor(self: Gradient) bool {
        for (self.stops) |stop| if (stop.color) |color| {
            if (color.containsCurrentColor()) return true;
        };
        return false;
    }

    /// Owned CSSOM copy: Color4 §15.5 resolves only dependent stop colors
    /// for the receiver. Already-computed geometry and Q56/Q57's inherited
    /// interpolation classification stay unchanged (Images4 §§2, 3.5).
    pub fn resolveCurrentColors(self: Gradient, allocator: Allocator, context: Color.Context) Allocator.Error!Gradient {
        var result = try self.clone(allocator);
        errdefer result.release(allocator);
        for (@constCast(result.stops)) |*stop| {
            if (stop.color) |color| {
                if (!color.containsCurrentColor()) continue;
                const resolved = try color.resolveComputed(allocator, context);
                color.release();
                stop.color = resolved;
            }
        }
        return result;
    }

    pub fn compute(self: Gradient, allocator: Allocator, scheme: Scheme, context: anytype) Allocator.Error!Gradient {
        var result = try self.clone(allocator);
        errdefer result.release(allocator);
        if (self.computed) return result;
        result.computed = true;
        result.legacy = true;
        // Q56/Q57: the per-case browser majority is not one browser's rule.
        // Classify ORIGINAL colors with the ELEMENT scheme before resolution;
        // copying the resulting metadata preserves it through inheritance.
        // Evidence: integrator-probes-1023j/-1023k/-1023l, CSS Color4 §13.2.
        for (self.stops) |stop| if (stop.color) |color| {
            result.legacy = result.legacy and color.usesLegacyGradientInterpolation(.{ .computed = scheme });
        };
        for (&result.numbers) |*number| if (number.*) |value| {
            const computed = try value.compute(context);
            value.release();
            number.* = computed;
        };
        if (result.position) |position| {
            const computed = try position.compute(allocator, context);
            position.unref();
            result.position = computed;
        }
        for (@constCast(result.stops)) |*stop| {
            if (stop.color) |color| {
                const computed = try context.color(color);
                color.release();
                stop.color = computed;
            }
            for (&stop.offsets) |*number| if (number.*) |value| {
                const computed = try value.compute(context);
                value.release();
                number.* = computed;
            };
        }
        // Images4 §3.5.3 is explicitly USED-value fixup, not this operation.
        return result;
    }

    pub fn serialize(self: Gradient, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        if (self.function.prefixed) try out.appendSlice(allocator, "-webkit-");
        if (self.function.repeating) try out.appendSlice(allocator, "repeating-");
        try out.appendSlice(allocator, @tagName(self.function.kind));
        try out.appendSlice(allocator, "-gradient(");
        const start = out.items.len;
        if (self.function.prefixed) if (self.position) |position| {
            try position.serialize(out, allocator);
            if (self.function.kind == .radial and (self.circle or self.numbers[1] != null or self.extent != .farthest_corner)) try out.appendSlice(allocator, ", ");
        };
        const behind_place = out.items.len;
        switch (self.function.kind) {
            .linear => {
                if (self.numbers[0]) |number| {
                    if (self.function.prefixed or !number.defaultAngle(180)) try number.serialize(out, allocator);
                } else if (self.corner) |corner| {
                    if (self.function.prefixed) {
                        try corner.opposite().serialize(out, allocator);
                    } else if (corner.horizontal != null or corner.vertical != .bottom) {
                        try out.appendSlice(allocator, "to ");
                        try corner.serialize(out, allocator);
                    }
                }
            },
            .radial => {
                if (self.numbers[1]) |radius| {
                    try radius.serialize(out, allocator);
                    if (self.numbers[2]) |second| {
                        try out.append(allocator, ' ');
                        try second.serialize(out, allocator);
                    }
                } else {
                    if (self.circle) try out.appendSlice(allocator, "circle");
                    if (self.extent != .farthest_corner) {
                        try separate(out, behind_place, allocator);
                        try out.appendSlice(allocator, extentName(self.extent));
                    }
                }
            },
            .conic => if (self.numbers[0]) |angle| {
                if (!angle.defaultAngle(0)) {
                    try out.appendSlice(allocator, "from ");
                    try angle.serialize(out, allocator);
                }
            },
        }
        if (!self.function.prefixed) if (self.position) |position| {
            if (!isCenter(position)) {
                try separate(out, start, allocator);
                try out.appendSlice(allocator, "at ");
                try position.serialize(out, allocator);
            }
        };
        if (self.method) |method| {
            const default: spaces.Space = if (self.legacy) .srgb else .oklab;
            if (method.space != default or method.hue != .shorter) {
                try separate(out, start, allocator);
                try out.appendSlice(allocator, "in ");
                try out.appendSlice(allocator, method.space.name());
                if (method.hue != .shorter) try out.print(allocator, " {s} hue", .{@tagName(method.hue)});
            }
        }
        if (out.items.len != start) try out.appendSlice(allocator, ", ");
        for (self.stops, 0..) |stop, i| {
            if (i != 0) try out.appendSlice(allocator, ", ");
            if (stop.color) |color| {
                if (self.computed) try color.serializeComputed(out, allocator) else try color.serializeSpecified(out, allocator);
            }
            for (stop.offsets, 0..) |number, j| if (number) |value| {
                // Images 4 §3 / Q40: a two-position color stop serializes
                // as two stops, through the same specified/computed color path.
                if (j != 0) if (stop.color) |color| {
                    try out.appendSlice(allocator, ", ");
                    if (self.computed) try color.serializeComputed(out, allocator) else try color.serializeSpecified(out, allocator);
                };
                if (stop.color != null or j != 0) try out.append(allocator, ' ');
                try value.serialize(out, allocator);
            };
        }
        try out.append(allocator, ')');
    }
};

fn queryNumeric(number: Numeric, comptime which: Query, geometry_length: bool) bool {
    return number == .value and switch (which) {
        .metrics => number.value.needsUnavailableMetrics(geometry_length),
        .tree => number.value.needsTreeCounts(),
        .random => number.value.needsRandomBase(),
    };
}
fn numericEql(a: ?Numeric, b: ?Numeric) bool {
    return if (a) |number| if (b) |other| number.eql(other) else false else b == null;
}
fn separate(out: *std.ArrayList(u8), start: usize, allocator: Allocator) Allocator.Error!void {
    if (out.items.len != start) try out.append(allocator, ' ');
}
/// Whether it is the middle, which a gradient has where nothing is said: `center` as it is written, and 50% 50% as it is computed.
fn isCenter(position: *const positions.Position) bool {
    if (position.data == .specified) return for (position.data.specified) |anchor| {
        if (anchor.edge != .center or anchor.offset != null) break false;
    } else true;
    for (position.data.computed) |offset| {
        if (offset.value != .length or offset.value.length.unit != .percent or offset.value.length.value != 50) return false;
    }
    return true;
}
fn extentName(extent: Extent) []const u8 {
    return switch (extent) {
        .closest_side => "closest-side",
        .closest_corner => "closest-corner",
        .farthest_side => "farthest-side",
        .farthest_corner => "farthest-corner",
    };
}
fn keyword(stream: *properties.Stream, name: []const u8) bool {
    const token = stream.peek();
    if (token.token_type != .ident or !tokens.nameEql(token.value, name)) return false;
    _ = stream.next();
    return true;
}

fn numeric(options: properties.ParseOptions, stream: *properties.Stream, kind: math.Kind, nonnegative: bool) Allocator.Error!?Numeric {
    const token = stream.peek();
    const grammar = math.Grammar{ .kind = kind, .minimum = if (nonnegative) 0 else -std.math.floatMax(f64) };
    if (math.isFunction(token)) {
        const value = try properties.mathValue(options, stream, grammar) orelse return null;
        return .{ .value = value };
    }
    if (kind == .angle or kind == .angle_percentage) {
        if (angles.parse(stream, true)) |angle| return .{ .angle = angle };
        if (kind == .angle_percentage and token.token_type == .percentage) {
            _ = stream.next();
            return .{ .value = .{ .length = .percent(token.numeric_value orelse return null) } };
        }
        return null;
    }
    // Use the existing strict scalar grammar; the public dimension builder
    // also validates units absent from LengthUnit without a copied unit list.
    var strict = options;
    strict.quirks = false;
    const saved = stream.*;
    const value = try properties.parseLonghand(strict, .margin_left, stream) orelse {
        stream.* = saved;
        return null;
    };
    if (value == .length and (kind == .length_percentage or value.length.unit != .percent) and (!nonnegative or value.length.value >= 0))
        return .{ .value = value };
    value.release();
    stream.* = saved;
    if (token.token_type == .dimension) {
        const unit = math.Unit.parse(token.unit orelse return null) orelse return null;
        const expression = try math.dimension(options.allocator, .{ .value = token.numeric_value orelse return null, .unit = unit }, grammar) orelse return null;
        _ = stream.next();
        return .{ .value = .{ .calculation = expression } };
    }
    return null;
}

pub fn interpolation(stream: *properties.Stream) ?Method {
    const token = stream.next();
    if (token.token_type != .ident) return null;
    var method = Method{ .space = spaces.Space.parse(token.value) orelse return null };
    if (method.space.hue() != null) {
        inline for (@typeInfo(spaces.HueMethod).@"enum".field_names, @typeInfo(spaces.HueMethod).@"enum".field_values) |field_name, field_value| {
            if (keyword(stream, field_name)) {
                if (!keyword(stream, "hue")) return null;
                method.hue = @fromBackingInt(@intCast(field_value));
                return method;
            }
        }
    }
    return method;
}

/// Return null for an invalid header, false for no header, true when present.
fn geometry(result: *Gradient, options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?bool {
    var present = false;
    switch (result.function.kind) {
        .linear => {
            result.numbers[0] = try numeric(options, stream, .angle, false);
            if (result.numbers[0] != null) return true;
            const prefixed = result.function.prefixed;
            if (!prefixed and !keyword(stream, "to")) return false;
            var corner = Corner{};
            for (0..2) |_| {
                if (keyword(stream, "left")) {
                    if (corner.horizontal != null) return null;
                    corner.horizontal = .left;
                } else if (keyword(stream, "right")) {
                    if (corner.horizontal != null) return null;
                    corner.horizontal = .right;
                } else if (keyword(stream, "top")) {
                    if (corner.vertical != null) return null;
                    corner.vertical = .top;
                } else if (keyword(stream, "bottom")) {
                    if (corner.vertical != null) return null;
                    corner.vertical = .bottom;
                } else break;
            }
            if (corner.horizontal == null and corner.vertical == null) return if (prefixed) false else null;
            result.corner = if (prefixed) corner.opposite() else corner;
            return true;
        },
        .radial => {
            if (result.function.prefixed) {
                const start = stream.*;
                result.position = try positions.parse(options, stream, .position);
                if (result.position == null) {
                    stream.* = start;
                } else {
                    const behind = stream.*;
                    if (stream.next().token_type != .comma) return null;
                    // (Its colours may stand behind that at once.)
                    if (try shape(result, options, stream) orelse return null) return true;
                    stream.* = behind;
                    return true;
                }
            }
            return shape(result, options, stream);
        },
        .conic => {
            if (keyword(stream, "from")) {
                result.numbers[0] = try numeric(options, stream, .angle, false) orelse return null;
                present = true;
            }
        },
    }
    return try placeOf(result, options, stream, present);
}

fn placeOf(result: *Gradient, options: properties.ParseOptions, stream: *properties.Stream, present: bool) Allocator.Error!?bool {
    if (result.function.prefixed or !keyword(stream, "at")) return present;
    result.position = try positions.parse(options, stream, .position) orelse return null;
    return true;
}

/// The shape and the size of a radial gradient, and its place where that stands behind them.
fn shape(result: *Gradient, options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?bool {
    var present = false;
    var shape_seen = false;
    var size_seen = false;
    for (0..2) |_| {
        if (keyword(stream, "circle")) {
            if (shape_seen) return null;
            result.circle = true;
            shape_seen = true;
            present = true;
            continue;
        }
        if (keyword(stream, "ellipse")) {
            if (shape_seen) return null;
            shape_seen = true;
            present = true;
            continue;
        }
        var extent: ?Extent = if (!result.function.prefixed) null else if (keyword(stream, "cover")) .farthest_corner else if (keyword(stream, "contain")) .closest_side else null;
        inline for (@typeInfo(Extent).@"enum".field_values) |field_value| {
            const candidate: Extent = @fromBackingInt(@intCast(field_value));
            if (extent == null and keyword(stream, extentName(candidate))) extent = candidate;
        }
        if (extent) |found| {
            if (size_seen) return null;
            result.extent = found;
            size_seen = true;
            present = true;
            continue;
        }
        const start = stream.*;
        const first = try numeric(options, stream, .length_percentage, true) orelse break;
        if (size_seen) {
            first.release();
            return null;
        }
        result.numbers[1] = first;
        result.numbers[2] = try numeric(options, stream, .length_percentage, true);
        if (result.numbers[2] == null and result.function.prefixed) return null;
        if (result.numbers[2] == null) {
            // Images3 §3.2.1 / Q31: a lone radius must be LENGTH.
            // Reparse the same tokens under that grammar; ParseScope
            // is immutable and locates random keys by source offset.
            first.release();
            result.numbers[1] = null;
            stream.* = start;
            result.numbers[1] = try numeric(options, stream, .length, true) orelse return null;
        }
        size_seen = true;
        present = true;
    }
    if (result.numbers[1] != null) {
        if (shape_seen and result.circle != (result.numbers[2] == null)) return null;
        result.circle = result.numbers[2] == null;
    }
    return placeOf(result, options, stream, present);
}

/// Room on the stack for the stops of a gradient that `readPlain` reads.
pub const PlainStops = struct {
    of: [8]Stop,

    pub fn init() PlainStops {
        return owned_room.unfilled(PlainStops);
    }
};

/// The gradient `text` is, when one look at it tells: `linear-gradient(` with an angle
/// in degrees or a side, if any, and colors that one look tells too, each with up to
/// two offsets that are lengths or percentages; its words in lower case. Its stops are
/// `room`'s, and nothing in it is counted. Null: `parse`'s to read.
pub fn readPlain(text: []const u8, room: *PlainStops) ?Gradient {
    const name = "linear-gradient(";
    if (!std.mem.startsWith(u8, text, name) or text[text.len - 1] != ')') return null;
    var parts: Parts = .{ .text = text[name.len .. text.len - 1] };
    var result = Gradient{ .function = .{ .kind = .linear, .repeating = false } };
    var part = parts.next() orelse return null;
    switch (part[0]) {
        '0'...'9', '.', '-' => {
            const decimal = tokens.Decimal.at(part) orelse return null;
            if (!std.mem.eql(u8, part[decimal.len..], "deg") or parts.ends != .comma) return null;
            result.numbers[0] = .{ .angle = .{ .number = decimal.value, .unit = .deg } };
            part = parts.next() orelse return null;
        },
        't' => if (std.mem.eql(u8, part, "to")) {
            var corner = Corner{};
            while (parts.ends == .space) {
                const side = parts.next() orelse return null;
                if (std.mem.eql(u8, side, "left") or std.mem.eql(u8, side, "right")) {
                    if (corner.horizontal != null) return null;
                    corner.horizontal = if (side.len == 4) .left else .right;
                } else if (std.mem.eql(u8, side, "top") or std.mem.eql(u8, side, "bottom")) {
                    if (corner.vertical != null) return null;
                    corner.vertical = if (side.len == 3) .top else .bottom;
                } else return null;
            }
            if (parts.ends != .comma or (corner.horizontal == null and corner.vertical == null)) return null;
            result.corner = corner;
            part = parts.next() orelse return null;
        },
        else => {},
    }
    var count: usize = 0;
    while (true) {
        if (count == room.of.len) return null;
        const color = plain_values.read(.color, part) orelse return null;
        // Colors of a function of their own, and those that are words, are legacy ones.
        room.of[count] = .{ .color = color.color };
        var offsets: usize = 0;
        while (parts.ends == .space) : (offsets += 1) {
            if (offsets == 2) return null;
            const offset = plain_values.read(.margin_left, parts.next() orelse return null) orelse return null;
            if (offset != .length) return null;
            room.of[count].offsets[offsets] = .{ .value = offset };
        }
        count += 1;
        if (parts.ends == .last) break;
        part = parts.next() orelse return null;
    }
    result.stops = room.of[0..count];
    return result;
}

/// The parts of a text between spaces and commas that stand in no brackets.
pub const Parts = struct {
    text: []const u8,
    at: usize = 0,
    /// What stands behind the last part, spaces aside.
    ends: enum { space, comma, last } = .last,

    /// Null at the end, and where a comma has no part before it.
    pub fn next(self: *Parts) ?[]const u8 {
        const text = self.text;
        var i = self.at;
        while (i < text.len and text[i] == ' ') i += 1;
        const start = i;
        var depth: usize = 0;
        while (i < text.len) : (i += 1) switch (text[i]) {
            ' ', ',' => if (depth == 0) break,
            '(' => depth += 1,
            ')' => depth -|= 1,
            else => {},
        };
        const part = text[start..i];
        if (part.len == 0) return null;
        while (i < text.len and text[i] == ' ') i += 1;
        self.ends = if (i == text.len) .last else if (text[i] == ',') .comma else .space;
        self.at = if (self.ends == .comma) i + 1 else i;
        return part;
    }
};

/// Images4 §3.5.1: one or more colors, optional interior nonadjacent hints,
/// and at most two positions per color. EOF closes the function (Syntax3
/// §5.5.10); every other unmatched delimiter or malformed token is rejected.
pub fn parse(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Gradient {
    const kind = function(stream.next()) orelse return null;
    if (stream.next().token_type != .left_paren) return null;
    var result = Gradient{ .function = kind };
    var transferred = false;
    defer if (!transferred) result.release(options.allocator);
    if (!kind.prefixed and keyword(stream, "in")) result.method = interpolation(stream) orelse return null;
    const header = try geometry(&result, options, stream) orelse return null;
    if (header and !kind.prefixed and result.method == null and keyword(stream, "in")) result.method = interpolation(stream) orelse return null;
    if (header or result.method != null) if (stream.next().token_type != .comma) return null;
    var stops: std.ArrayList(Stop) = .empty;
    defer {
        for (stops.items) |stop| stop.release();
        stops.deinit(options.allocator);
    }
    var previous_hint = true;
    const numeric_kind: math.Kind = if (kind.kind == .conic) .angle_percentage else .length_percentage;
    while (true) {
        var stop = Stop{};
        defer stop.release();
        var strict = options;
        strict.quirks = false;
        const saved = stream.*;
        if (try properties.parseLonghand(strict, .color, stream)) |color| {
            if (color != .color) {
                color.release();
                return null;
            }
            stop.color = color.color;
            result.legacy = result.legacy and color.color.usesLegacyGradientInterpolation(.specified);
        } else stream.* = saved;
        stop.offsets[0] = try numeric(options, stream, numeric_kind, false);
        if (stop.color == null) {
            if (stop.offsets[0] == null or previous_hint) return null;
        } else if (stop.offsets[0] != null) stop.offsets[1] = try numeric(options, stream, numeric_kind, false);
        previous_hint = stop.color == null;
        try stops.append(options.allocator, stop);
        stop.retain();
        switch (stream.next().token_type) {
            .comma => continue,
            .right_paren, .eof => break,
            else => return null,
        }
    }
    if (previous_hint) return null;
    result.stops = try stops.toOwnedSlice(options.allocator);
    transferred = true;
    return result;
}
