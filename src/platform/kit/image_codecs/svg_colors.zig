//! The colors of an SVG picture, as CSS writes them (CSS Color 4), for NanoSVG,
//! which knows six digits and small names, takes every other one for gray, and has
//! the alpha of a color apart from it (GitHub #1575).

const std = @import("std");

pub const Color = struct {
    red: u8 = 0,
    green: u8 = 0,
    blue: u8 = 0,
    alpha: f32 = 1,

    pub const black: Color = .{};
};

/// svg.c's: the library's own table of names, 0xbbggrr, and less than 0 for none.
extern fn crane_svg_named_color(name: [*:0]const u8) callconv(.c) c_int;

/// `text` as a color, `current` being that of the element (`currentColor`), or null
/// for what is none.
pub fn parse(text: []const u8, current: Color) ?Color {
    if (text.len == 0) return null;
    if (text[0] == '#') return ofDigits(text[1..]);
    if (text[text.len - 1] == ')') return ofFunction(text[0 .. text.len - 1]);
    var buffer: [24]u8 = @splat(0);
    if (text.len >= buffer.len) return null;
    const name = std.ascii.lowerString(&buffer, text);
    if (std.mem.eql(u8, name, "currentcolor")) return current;
    if (std.mem.eql(u8, name, "transparent")) return .{ .alpha = 0 };
    // (CSS has had this one since the library's list was made.)
    if (std.mem.eql(u8, name, "rebeccapurple")) return .{ .red = 102, .green = 51, .blue = 153 };
    const known = crane_svg_named_color(buffer[0..name.len :0].ptr);
    if (known < 0) return null;
    return .{ .red = @truncate(@as(u32, @intCast(known))), .green = @truncate(@as(u32, @intCast(known)) >> 8), .blue = @truncate(@as(u32, @intCast(known)) >> 16) };
}

/// An opacity: a number, or a percentage, of no less than 0 and no more than 1.
pub fn fraction(text: []const u8) ?f32 {
    var rest = text;
    const part = partOf(&rest) orelse return null;
    if (rest.len != 0 or (part.unit != .number and part.unit != .@"%")) return null;
    return @floatCast(std.math.clamp(part.of(1), 0, 1));
}

/// 3 or 4 digits, each for two, or 6 or 8.
fn ofDigits(text: []const u8) ?Color {
    var samples: [4]u8 = .{ 0, 0, 0, 255 };
    const each: usize = switch (text.len) {
        3, 4 => 1,
        6, 8 => 2,
        else => return null,
    };
    for (samples[0 .. text.len / each], 0..) |*sample, i| {
        const high = std.fmt.charToDigit(text[i * each], 16) catch return null;
        const low = std.fmt.charToDigit(text[i * each + each - 1], 16) catch return null;
        sample.* = high * 16 + low;
    }
    return .{ .red = samples[0], .green = samples[1], .blue = samples[2], .alpha = @as(f32, @floatFromInt(samples[3])) / 255 };
}

const Part = struct {
    number: f64,
    unit: Unit,

    const Unit = enum { number, @"%", deg, rad, grad, turn };

    /// Of `whole`, which a percentage is one of a hundred parts of.
    fn of(self: Part, whole: f64) f64 {
        return if (self.unit == .@"%") self.number / 100 * whole else self.number;
    }
};

/// `rgb()` and `hsl()`, with an alpha or without one: commas between all of it, as CSS
/// had it first, or white spaces and a slash before the alpha.
fn ofFunction(text: []const u8) ?Color {
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const Function = enum { rgb, rgba, hsl, hsla };
    var buffer: [4]u8 = undefined;
    if (open > buffer.len) return null;
    const function = std.meta.stringToEnum(Function, std.ascii.lowerString(&buffer, text[0..open])) orelse return null;
    var parts: [4]Part = undefined;
    var count: usize = 0;
    var commas: usize = 0;
    var slash = false;
    var rest = std.mem.trim(u8, text[open + 1 ..], white);
    while (rest.len != 0) {
        if (count == parts.len) return null;
        parts[count] = partOf(&rest) orelse return null;
        count += 1;
        rest = std.mem.trimStart(u8, rest, white);
        if (rest.len == 0) break;
        if (rest[0] == ',') commas += 1 else if (rest[0] == '/' and count == 3) slash = true else continue;
        rest = std.mem.trimStart(u8, rest[1..], white);
        if (rest.len == 0) return null;
    }
    if (count < 3 or (commas != 0 and (commas != count - 1 or slash)) or (commas == 0 and count == 4 and !slash)) return null;
    const alpha: f32 = if (count == 4) @floatCast(std.math.clamp(parts[3].of(1), 0, 1)) else 1;
    switch (function) {
        .rgb, .rgba => {
            for (parts[0..3]) |part| if (part.unit != .number and part.unit != .@"%") return null;
            return .{ .red = sampleOf(parts[0].of(255)), .green = sampleOf(parts[1].of(255)), .blue = sampleOf(parts[2].of(255)), .alpha = alpha };
        },
        .hsl, .hsla => {
            // (With commas the other two are percentages, as they were at first.)
            for (parts[1..3]) |part| if (part.unit != .@"%" and (part.unit != .number or commas != 0)) return null;
            const hue: f64 = switch (parts[0].unit) {
                .number, .deg => parts[0].number,
                .rad => parts[0].number * 180 / std.math.pi,
                .grad => parts[0].number * 0.9,
                .turn => parts[0].number * 360,
                .@"%" => return null,
            };
            const saturation = std.math.clamp(parts[1].number / 100, 0, 1);
            const light = std.math.clamp(parts[2].number / 100, 0, 1);
            // CSS Color 4, 7.1.
            var samples: [3]u8 = undefined;
            for (&samples, [_]f64{ 0, 8, 4 }) |*sample, n| {
                const k = @mod(n + hue / 30, 12);
                sample.* = sampleOf(255 * (light - saturation * @min(light, 1 - light) * @max(-1, @min(k - 3, @min(9 - k, 1)))));
            }
            return .{ .red = samples[0], .green = samples[1], .blue = samples[2], .alpha = alpha };
        },
    }
}

fn sampleOf(value: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
}

/// A number and its unit, off the beginning of `rest`.
fn partOf(rest: *[]const u8) ?Part {
    const text = rest.*;
    var at: usize = @import("svg_styles.zig").numberLength(text);
    if (at == 0) {
        if (!std.ascii.startsWithIgnoreCase(text, "none")) return null;
        rest.* = text[4..];
        return .{ .number = 0, .unit = .number };
    }
    // (One that no double holds is as large as one can be, and is held to what a sample is.)
    const number = std.fmt.parseFloat(f64, text[0..at]) catch return null;
    if (std.math.isNan(number)) return null;
    const from = at;
    while (at < text.len and (std.ascii.isAlphabetic(text[at]) or text[at] == '%')) at += 1;
    var buffer: [4]u8 = undefined;
    if (at - from > buffer.len) return null;
    const unit: Part.Unit = if (at == from) .number else std.meta.stringToEnum(Part.Unit, std.ascii.lowerString(&buffer, text[from..at])) orelse return null;
    rest.* = text[at..];
    return .{ .number = if (std.math.isInf(number)) std.math.copysign(@as(f64, 1e300), number) else number, .unit = unit };
}

const white = " \t\r\n\x0c";
