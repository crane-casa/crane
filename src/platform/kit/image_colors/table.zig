//! What a profile's table says of a picture's numbers (ICC.1:2022 8.10, 10.10 to 10.12; GitHub #2437): the profiles of printers, whose pictures are in four inks, of scanners and
//! of some cameras.
//!
//! A table has a colour for some amounts of each ink, and a colour between them is by how near they are: linearly, of the eight points around it, or of the sixteen for four inks.
//! The text does not say how. Safari 27.3 has the same colours within 4 of 255 for 32 mixtures of ink, and so has Chrome 160 where there is no black ink in one; Firefox 162
//! does not read a table of four.
//!
//! Whatever can be counted once is: where each of the 256 numbers of a channel stands between two points, and the points themselves in what the colour is made of. For a pixel
//! are left the points around it, a cube, a matrix and three numbers to look up; and the pixels of a photograph repeat, so that one of the last colours is mostly it.

const std = @import("std");
const bytes_of = @import("profile.zig");
const Error = bytes_of.Error;
const int = bytes_of.int;
const is = bytes_of.is;
const some = bytes_of.some;
/// Inline in a release, for its speed alone.
const hot = @import("invariant").hot;

const V = @Vector(4, f32);
pub const Matrix = [3][3]f64;

/// How bright the light is that is so many 4,096ths of all, as a number from 0 to 255: between two of them a line is as near to sRGB's curve as a byte can say.
pub const steps = 4096;
pub const Brightness = [steps + 1]f32;

/// sRGB's curve, and Display P3's (CSS Color 4 10.2).
pub fn encoded(light: f64) f64 {
    return if (light <= 0.0031308) 12.92 * light else 1.055 * std.math.pow(f64, light, 1.0 / 2.4) - 0.055;
}

pub fn brightnessOf(brightness: *Brightness) void {
    for (brightness, 0..) |*number, i| number.* = @floatCast(255 * encoded(@as(f64, @floatFromInt(i)) / steps));
}

/// The number of a light.
pub fn numberOf(brightness: *const Brightness, light: f32) callconv(hot) u8 {
    return @intFromFloat(along(brightness, light) + 0.5);
}

fn along(line: *const [steps + 1]f32, x: f32) callconv(hot) f32 {
    const place = std.math.clamp(x, 0, 1) * steps;
    const at: usize = @intFromFloat(place);
    const before = line[at];
    return before + (line[@min(at + 1, steps)] - before) * (place - @as(f32, @floatFromInt(at)));
}

/// Whose table: the one for what the file wants to be shown for, or any.
pub const Which = enum { wanted, any };

pub const Table = struct {
    channels: u32,
    /// Where each number of each channel stands: the point below it, and how far it is on the way to the next one.
    places: [4][256]Place,
    /// How far the next point of each channel is.
    strides: [4]u32,
    /// All of those together.
    span: u32,
    points: []V,
    /// What is done to a colour between the points, where that is not in the points already.
    after: ?*const After,
    is_lab: bool,
    /// How much of red, green and blue each of X, Y and Z is.
    columns: [3]V,
    /// The number of a light that is so many 16,384ths of all: where the curve is steepest that is a fifth of a number.
    numbers: *const [shades + 1]u8,
    /// Colours that were found already: in a photograph of 12 million pixels, with a camera's noise in it, one of two pixels has its own here.
    last: [1 << kept_bits]Kept,

    const Place = struct { at: u32, part: f32 };
    const Kept = struct { of: u32, is: u32 };
    const kept_bits = 12;
    const shades = 16_384;

    /// The numbers of `pixels` as those of the space. Three channels leave the fourth, which is how opaque a pixel is; four inks make an opaque one.
    pub fn apply(self: *Table, pixels: [][4]u8) void {
        if (self.channels == 3) self.applyTo(3, pixels) else self.applyTo(4, pixels);
    }

    fn applyTo(self: *Table, comptime channels: usize, pixels: [][4]u8) void {
        for (pixels) |*pixel| {
            const alpha = if (channels == 3) pixel[3] else 255;
            if (channels == 3) pixel[3] = 0;
            const own: u32 = @bitCast(pixel.*);
            const kept = &self.last[slotOf(own)];
            if (kept.of != own) kept.* = .{ .of = own, .is = @bitCast(self.colorOf(channels, pixel.*)) };
            pixel.* = @bitCast(kept.is);
            pixel[3] = alpha;
        }
    }

    fn slotOf(own: u32) usize {
        return (own *% 0x9E37_79B1) >> (32 - kept_bits);
    }

    fn colorOf(self: *const Table, comptime channels: usize, pixel: [4]u8) [4]u8 {
        const light = self.lightOf(self.between(channels, pixel));
        const place: @Vector(4, u32) = @intFromFloat(@min(@max(light, @as(V, @splat(0))), @as(V, @splat(1))) * @as(V, @splat(shades)) + @as(V, @splat(0.5)));
        return .{ self.numbers[place[0]], self.numbers[place[1]], self.numbers[place[2]], 0 };
    }

    /// The colour between the points around it.
    fn between(self: *const Table, comptime channels: usize, pixel: [4]u8) callconv(hot) V {
        var at: usize = 0;
        var parts: [channels]f32 = undefined;
        var strides: [channels]usize = undefined;
        inline for (&parts, &strides, 0..) |*part, *stride, channel| {
            const place = self.places[channel][pixel[channel]];
            at += place.at;
            part.* = place.part;
            stride.* = self.strides[channel];
        }
        // (Looked at once: the last point of the cell is the farthest.)
        const cell = self.points[at..][0 .. self.span + 1].ptr;
        const without = within(cell, strides[0..3].*, parts[0..3].*);
        // Of black there is none in much of a photograph.
        if (channels == 3 or parts[channels - 1] == 0) return without;
        return toward(without, within(cell + strides[channels - 1], strides[0..3].*, parts[0..3].*), parts[channels - 1]);
    }

    /// The colour between the points that differ in the first three channels.
    fn within(cell: [*]const V, strides: [3]usize, parts: [3]f32) callconv(hot) V {
        var sides: [2]V = undefined;
        inline for (&sides, 0..) |*side, first| {
            const one = cell + first * strides[0];
            const other = one + strides[1];
            side.* = toward(toward(one[0], one[strides[2]], parts[2]), toward(other[0], other[strides[2]], parts[2]), parts[1]);
        }
        return toward(sides[0], sides[1], parts[0]);
    }

    fn toward(from: V, to: V, part: f32) callconv(hot) V {
        return from + (to - from) * @as(V, @splat(part));
    }

    /// How much red, green and blue light a colour is.
    fn lightOf(self: *const Table, between_points: V) callconv(hot) V {
        var color = if (self.after) |after| spaceOf(self.is_lab, after.is_scaled_by, after.of(between_points)) else between_points;
        if (self.is_lab) color = cubed(color);
        const x: V = @splat(color[0]);
        const y: V = @splat(color[1]);
        const z: V = @splat(color[2]);
        return x * self.columns[0] + y * self.columns[1] + z * self.columns[2];
    }

    /// CIELAB's way back (ISO 11664-4), of the three that `spaceOf` makes.
    fn cubed(t: V) callconv(hot) V {
        const small = (t - @as(V, @splat(16.0 / 116.0))) * @as(V, @splat(108.0 / 841.0));
        return @select(f32, t > @as(V, @splat(6.0 / 29.0)), t * t * t, small);
    }

    /// The space of 6.3.4 from numbers between 0 and 1: X, Y and Z as they are, and for L*, a* and b* what their cubes are made of.
    fn spaceOf(is_lab: bool, scale: f32, color: V) callconv(hot) V {
        if (!is_lab) return color * @as(V, @splat(scale));
        const own = color * @as(V, .{ 100.0 / 116.0, 255.0 / 500.0, -255.0 / 200.0, 0 }) * @as(V, @splat(scale)) + V{ 16.0 / 116.0, -128.0 / 500.0, 128.0 / 200.0, 0 };
        return @as(V, @splat(own[0])) + V{ own[1], 0, own[2], 0 };
    }

    /// Whether a colour of it has none of the light of sRGB, but less than none (`columns` are those of sRGB).
    pub fn isWide(self: *const Table) bool {
        for (self.points) |point| {
            const light = self.lightOf(point);
            // (Ten thousandths less than nothing are how a table is rounded.)
            if (@min(light[0], light[1], light[2]) < -0.01) return true;
        }
        return false;
    }

    /// Into the space that has so much of the light of sRGB in each of its own.
    pub fn into(self: *Table, matrix: Matrix) void {
        for (&self.columns) |*column| {
            const own = column.*;
            inline for (0..3) |i| column[i] = @floatCast(matrix[i][0] * own[0] + matrix[i][1] * own[1] + matrix[i][2] * own[2]);
        }
        // (What stands for "nothing yet" in every place is what is right in one of them.)
        const none: [4]u8 = @splat(0);
        const is_so: u32 = @bitCast(if (self.channels == 3) self.colorOf(3, none) else self.colorOf(4, none));
        @memset(&self.last, .{ .of = 0, .is = is_so });
    }
};

/// The curves and the matrix behind the points.
const After = struct {
    curves: ?[3]Line,
    columns: [3]V,
    offset: V,
    last: [3]Line,
    is_scaled_by: f32,

    const Line = *const [steps + 1]f32;

    fn of(self: *const After, color: V) V {
        var own = color;
        if (self.curves) |curves| {
            own = bent(curves, own);
            // 10.12.5: "shall be clipped to the range 0,0 to 1,0".
            own = @as(V, @splat(own[0])) * self.columns[0] + @as(V, @splat(own[1])) * self.columns[1] + @as(V, @splat(own[2])) * self.columns[2] + self.offset;
        }
        return bent(self.last, own);
    }

    fn bent(lines: [3]Line, color: V) callconv(hot) V {
        return .{ along(lines[0], color[0]), along(lines[1], color[1]), along(lines[2], color[2]), 0 };
    }
};

/// Of a cell's size none is asked for that is larger than the largest a printer's profile has: 33 points for each of four inks.
const most_points = 33 * 33 * 33 * 33;

/// The table of a profile for pictures of so many channels, from its numbers to the light of sRGB, whose matrix `xyz_to_srgb` is (`Table.into` makes it whole). null: there is none that can be read.
pub fn of(arena: std.mem.Allocator, profile: []const u8, channels: u32, which: Which, xyz_to_srgb: Matrix) error{OutOfMemory}!?*Table {
    return read(arena, profile, channels, which, xyz_to_srgb) catch |err| switch (err) {
        error.OutOfMemory => |out| return out,
        error.Unread => null,
    };
}

fn read(arena: std.mem.Allocator, profile: []const u8, channels: u32, which: Which, xyz_to_srgb: Matrix) (Error || error{OutOfMemory})!*Table {
    // 7.2: the signature, for what kind of picture it is, and whose numbers its tables have.
    if (!try is(profile, 36, "acsp") or !(if (channels == 3) try is(profile, 16, "RGB ") else try is(profile, 16, "CMYK"))) return error.Unread;
    const is_lab = try is(profile, 20, "Lab ");
    if (!is_lab and !try is(profile, 20, "XYZ ")) return error.Unread;
    const element = try chosen(profile, which);
    const table = try arena.create(Table);
    table.* = .{ .channels = channels, .places = @splat(@splat(.{ .at = 0, .part = 0 })), .strides = @splat(0), .span = 0, .points = &.{}, .after = null, .is_lab = is_lab, .columns = undefined, .numbers = undefined, .last = undefined };
    // 6.3.4.2: the white of the space is by D50.
    const white: [3]f64 = if (is_lab) .{ 0.9642, 1, 0.8249 } else .{ 1, 1, 1 };
    for (&table.columns, 0..) |*column, k| column.* = .{ @floatCast(xyz_to_srgb[0][k] * white[k]), @floatCast(xyz_to_srgb[1][k] * white[k]), @floatCast(xyz_to_srgb[2][k] * white[k]), 0 };
    if (try is(element, 0, "mAB ")) try readCurves(arena, table, element) else try readPlain(arena, table, element);
    const numbers = try arena.create([Table.shades + 1]u8);
    for (numbers, 0..) |*number, i| number.* = @intFromFloat(@round(255 * encoded(@as(f64, @floatFromInt(i)) / Table.shades)));
    table.numbers = numbers;
    return table;
}

/// 8.10.2: the table of what the profile is to be used for (7.2.15), or the first one.
fn chosen(profile: []const u8, which: Which) Error![]const u8 {
    if (which == .any) {
        for ([_]*const [4]u8{ "A2B0", "A2B1", "A2B2" }) |name| return bytes_of.tag(profile, name) catch continue;
        return error.Unread;
    }
    switch (try int(u32, profile, 64) & 0xFFFF) {
        1, 3 => if (bytes_of.tag(profile, "A2B1")) |element| return element else |_| {},
        2 => if (bytes_of.tag(profile, "A2B2")) |element| return element else |_| {},
        else => {},
    }
    return bytes_of.tag(profile, "A2B0");
}

/// 10.10 and 10.11, `mft2` and `mft1`: a curve for each channel, the points, a curve for each number of theirs. (Their matrix is for pictures in XYZ.)
fn readPlain(arena: std.mem.Allocator, table: *Table, element: []const u8) (Error || error{OutOfMemory})!void {
    const is_wide = try is(element, 0, "mft2");
    if (!is_wide and !try is(element, 0, "mft1")) return error.Unread;
    const channels = table.channels;
    if (try int(u8, element, 8) != channels or try int(u8, element, 9) != 3) return error.Unread;
    const grid = try int(u8, element, 10);
    const before: usize = if (is_wide) try int(u16, element, 48) else 256;
    const behind: usize = if (is_wide) try int(u16, element, 50) else 256;
    if (@min(grid, before, behind) < 2) return error.Unread;
    var grids: [4]u32 = @splat(grid);
    const count = try placed(table, &grids);
    var at: usize = if (is_wide) 52 else 48;
    for (0..channels) |channel| at += placeChannel(table, channel, grid, .{ .points = try .of(element, at, before, is_wide) });
    const points: bytes_of.Numbers = try .of(element, at, count * 3, is_wide);
    at += points.bytes.len;
    var curves: [3]bytes_of.Curve = undefined;
    for (&curves) |*curve| {
        curve.* = .{ .points = try .of(element, at, behind, is_wide) };
        at += curve.points.bytes.len;
    }
    // 6.3.4.2: with two bytes L* of 100 is FF00h, in this type also in a profile of version 4 (10.10).
    const scale: f64 = if (!table.is_lab) most_xyz else if (is_wide) 65535.0 / 65280.0 else 1;
    try pointed(arena, table, points, count, null, curves, scale);
}

/// 10.12, `mAB `: curves, points, curves, a matrix, curves, of which there may be fewer.
fn readCurves(arena: std.mem.Allocator, table: *Table, element: []const u8) (Error || error{OutOfMemory})!void {
    const channels = table.channels;
    if (try int(u8, element, 8) != channels or try int(u8, element, 9) != 3) return error.Unread;
    const offsets = [5]u32{ try int(u32, element, 12), try int(u32, element, 16), try int(u32, element, 20), try int(u32, element, 24), try int(u32, element, 28) };
    const last_at, const matrix_at, const curves_at, const points_at, const first_at = offsets;
    if (last_at == 0) return error.Unread;
    // Without points three channels are the three numbers.
    var grids: [4]u32 = @splat(2);
    var points: bytes_of.Numbers = .{ .bytes = &.{ 0, 0, 0, 0, 0, 255, 0, 255, 0, 0, 255, 255, 255, 0, 0, 255, 0, 255, 255, 255, 0, 255, 255, 255 }, .is_wide = false };
    if (points_at == 0 and channels != 3) return error.Unread;
    if (points_at != 0) for (grids[0..channels], 0..) |*grid, i| {
        grid.* = try int(u8, element, points_at +| i);
    };
    const count = try placed(table, &grids);
    if (points_at != 0) points = try .of(element, points_at +| 20, count * 3, switch (try int(u8, element, points_at +| 16)) {
        1 => false,
        2 => true,
        else => return error.Unread,
    });
    var at: usize = first_at;
    for (0..channels) |channel| {
        const line: bytes_of.Curve = .{ .function = .{ .g = 1 } };
        _ = placeChannel(table, channel, grids[channel], if (points_at != 0 and first_at != 0) try next(element, &at) else line);
    }
    var middle: ?Middle = null;
    if (matrix_at != 0) {
        middle = .{ .curves = undefined, .numbers = undefined };
        for (&middle.?.numbers, 0..) |*number, i| number.* = @floatCast(try bytes_of.fixed(element, matrix_at +| 4 * i));
        at = curves_at;
        for (&middle.?.curves) |*curve| curve.* = if (curves_at != 0) try next(element, &at) else .{ .function = .{ .g = 1 } };
    }
    at = last_at;
    var curves: [3]bytes_of.Curve = undefined;
    for (&curves) |*curve| curve.* = try next(element, &at);
    try pointed(arena, table, points, count, middle, curves, if (table.is_lab) 1 else most_xyz);
}

/// 6.3.4.3: how much X, Y or Z the highest number is.
const most_xyz = 65535.0 / 32768.0;

const Middle = struct { curves: [3]bytes_of.Curve, numbers: [12]f32 };

/// One curve behind another, each from a multiple of four.
fn next(element: []const u8, at: *usize) Error!bytes_of.Curve {
    if (at.* > element.len) return error.Unread;
    const own = try bytes_of.Curve.read(element[at.*..]);
    at.* += std.mem.alignForward(usize, own.len, 4);
    return own.curve;
}

/// How many points a table has whose channels have `grids`, and how far they stand from one another: "the first channel varies least rapidly".
fn placed(table: *Table, grids: *[4]u32) Error!usize {
    var count: usize = 1;
    var channel = table.channels;
    while (channel > 0) {
        channel -= 1;
        const grid = grids[channel];
        if (grid == 0) return error.Unread;
        // (A channel of one point says nothing: its two are one.)
        table.strides[channel] = if (grid > 1) @intCast(count) else 0;
        table.span += table.strides[channel];
        count *= grid;
        if (count > most_points) return error.Unread;
    }
    return count;
}

/// Where the numbers of `channel` stand by its curve, whose bytes are answered.
fn placeChannel(table: *Table, channel: usize, grid: u32, curve: bytes_of.Curve) usize {
    for (&table.places[channel], 0..) |*own, byte| {
        const on = std.math.clamp(curve.at(@as(f64, @floatFromInt(byte)) / 255), 0, 1) * @as(f64, @floatFromInt(grid - 1));
        // (The last point is the end of the cell before it.)
        const below: u32 = @min(@as(u32, @intFromFloat(on)), grid -| 2);
        own.* = .{ .at = below * table.strides[channel], .part = @floatCast(on - @as(f64, @floatFromInt(below))) };
    }
    return switch (curve) {
        .points => |points| points.bytes.len,
        .function => 0,
    };
}

/// The points, and what is behind them: in the points themselves, where that is a line.
fn pointed(arena: std.mem.Allocator, table: *Table, numbers: bytes_of.Numbers, count: usize, middle: ?Middle, last: [3]bytes_of.Curve, scale: f64) error{OutOfMemory}!void {
    table.points = try arena.alloc(V, count);
    for (table.points, 0..) |*point, i| point.* = .{ @floatCast(numbers.number(3 * i)), @floatCast(numbers.number(3 * i + 1)), @floatCast(numbers.number(3 * i + 2)), 0 };
    const lines = try linesOf(arena, last);
    if (middle == null and isStraight(lines)) {
        for (table.points) |*point| point.* = Table.spaceOf(table.is_lab, @floatCast(scale), point.*);
        return;
    }
    const after = try arena.create(After);
    after.* = .{ .curves = null, .columns = undefined, .offset = undefined, .last = lines, .is_scaled_by = @floatCast(scale) };
    if (middle) |own| {
        const e = own.numbers;
        after.curves = try linesOf(arena, own.curves);
        after.columns = .{ .{ e[0], e[3], e[6], 0 }, .{ e[1], e[4], e[7], 0 }, .{ e[2], e[5], e[8], 0 } };
        after.offset = .{ e[9], e[10], e[11], 0 };
    }
    table.after = after;
}

fn linesOf(arena: std.mem.Allocator, curves: [3]bytes_of.Curve) error{OutOfMemory}![3]After.Line {
    const lines = try arena.create([3][steps + 1]f32);
    for (lines, curves) |*line, curve| for (line, 0..) |*y, i| {
        y.* = @floatCast(curve.at(@as(f64, @floatFromInt(i)) / steps));
    };
    return .{ &lines[0], &lines[1], &lines[2] };
}

fn isStraight(lines: [3]After.Line) bool {
    for (lines) |line| for (line, 0..) |y, i| {
        if (@abs(y - @as(f32, @floatFromInt(i)) / steps) > 1.0 / 20_000.0) return false;
    };
    return true;
}
