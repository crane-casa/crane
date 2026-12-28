//! The colour spaces of a 2D context's pixels, and their numbers (HTML 4.12.5.1.2 `colorSpace` and `colorType`; 4.12.5.1.16, the ImageData interface; GitHub #717).
//!
//! A bitmap's pixels are in the space that its context was made with: a picture of another one is converted when it is drawn, a colour when it is painted, and what
//! `getImageData` hands out when it is read. "The colors must be converted [...] in such a way that round-trips within the same color space are lossless" is so,
//! since nothing is done where the two are one; what the other space has no number for is cut to its nearest one in bytes, and stays beyond 0 to 1 in halves.
//!
//! The matrices are CSS Color 4's (css.color_spaces). A whole picture goes by tables: 256 numbers for a byte's light, and 4,096 for the way back, between which a
//! straight line is less than a quarter of a step from the curve.

const std = @import("std");
const css = @import("css");
const enums = @import("enums");
const image_sources = @import("image_sources.zig");

pub const Space = css.color_spaces.Space;

pub fn spaceOf(of: enums.PredefinedColorSpace) Space {
    return switch (of) {
        ._srgb_ => .srgb,
        ._srgb_linear_ => .srgb_linear,
        ._display_p3_ => .display_p3,
        ._display_p3_linear_ => .display_p3_linear,
    };
}

/// A colour's numbers in another space, those of 0 to 1 and beyond.
pub fn converted(from: Space, to: Space, channels: [3]f32) [3]f32 {
    if (from == to) return channels;
    const out = css.color_spaces.convertChannels(from, to, .{ channels[0], channels[1], channels[2] });
    return .{ @floatCast(out[0]), @floatCast(out[1]), @floatCast(out[2]) };
}

/// The byte of a number of 0 to 1.
pub fn byteOf(number: f32) u8 {
    return if (number > 0) @intFromFloat(@min(number, 1) * 255 + 0.5) else 0;
}

pub fn numberOf(byte: u8) f32 {
    return @as(f32, @floatFromInt(byte)) / 255;
}

/// Pixels of bytes, from one space to another.
pub const Converter = struct {
    /// Of each byte, how much light it is.
    light: [256]f32,
    /// To the light of the other space.
    matrix: [3][3]f32,
    /// The way back, at each of the 4,096 parts of the light and behind the last.
    number: [steps + 1]f32,
    /// The last pixel: most stand beside one like it.
    last: [4]u8 = @splat(0),
    was: [4]u8 = @splat(0),

    const steps = 4096;

    /// Null: there is nothing to do.
    pub fn init(from: Space, to: Space) ?Converter {
        if (from == to) return null;
        var self: Converter = .{ .light = undefined, .matrix = undefined, .number = undefined };
        for (&self.light, 0..) |*light, byte| light.* = converted(from, linear(from), @splat(numberOf(@intCast(byte))))[0];
        for (0..3) |i| {
            var unit: [3]f32 = @splat(0);
            unit[i] = 1;
            const column = converted(linear(from), linear(to), unit);
            for (0..3) |row| self.matrix[row][i] = column[row];
        }
        for (&self.number, 0..) |*number, i| number.* = 255 * converted(linear(to), to, @splat(@as(f32, @floatFromInt(i)) / steps))[0];
        return self;
    }

    fn linear(space: Space) Space {
        return if (space == .display_p3 or space == .display_p3_linear) .display_p3_linear else .srgb_linear;
    }

    /// A colour that is not multiplied by its alpha.
    pub fn straight(self: *Converter, pixel: [4]u8) [4]u8 {
        if (@as(u32, @bitCast(pixel)) == @as(u32, @bitCast(self.last))) return self.was;
        var out: [4]u8 = .{ 0, 0, 0, pixel[3] };
        for (out[0..3], self.matrix) |*channel, row| {
            const light = row[0] * self.light[pixel[0]] + row[1] * self.light[pixel[1]] + row[2] * self.light[pixel[2]];
            const place = std.math.clamp(light, 0, 1) * steps;
            const at: usize = @intFromFloat(place);
            const before = self.number[at];
            const after = self.number[@min(at + 1, steps)];
            channel.* = @intFromFloat(before + (after - before) * (place - @as(f32, @floatFromInt(at))) + 0.5);
        }
        self.last = pixel;
        self.was = out;
        return out;
    }

    pub fn all(self: *Converter, pixels: [][4]u8, alpha: @FieldType(image_sources.ImageSource, "alpha")) void {
        for (pixels) |*pixel| pixel.* = switch (alpha) {
            .straight => self.straight(pixel.*),
            .premultiplied => multiplied(self.straight(divided(pixel.*))),
        };
    }
};

pub fn divided(p: [4]u8) [4]u8 {
    if (p[3] == 255) return p;
    return .{ image_sources.unpremultiply(p[0], p[3]), image_sources.unpremultiply(p[1], p[3]), image_sources.unpremultiply(p[2], p[3]), p[3] };
}

pub fn multiplied(p: [4]u8) [4]u8 {
    if (p[3] == 255) return p;
    return .{ image_sources.premultiply(p[0], p[3]), image_sources.premultiply(p[1], p[3]), image_sources.premultiply(p[2], p[3]), p[3] };
}

/// `source`, or a copy of it in `space`, whose pixels are `arena`'s.
pub fn inSpace(arena: std.mem.Allocator, source: image_sources.ImageSource, space: Space) std.mem.Allocator.Error!image_sources.ImageSource {
    var converter = Converter.init(source.space, space) orelse return source;
    var out = source;
    const pixels = try arena.dupe(u8, source.pixels);
    converter.all(image_sources.asPixels(pixels), source.alpha);
    out.pixels = pixels;
    out.space = space;
    return out;
}

/// The numbers of an ImageData: "rgba-unorm8" or "rgba-float16", not multiplied by the alpha, as they stand in its array.
pub const Data = union(enum) {
    bytes: []align(1) [4]u8,
    halves: []align(1) [4]f16,

    pub fn of(array: []u8, is_halves: bool) Data {
        return if (is_halves) .{ .halves = std.mem.bytesAsSlice([4]f16, array[0 .. array.len & ~@as(usize, 7)]) } else .{ .bytes = std.mem.bytesAsSlice([4]u8, array[0 .. array.len & ~@as(usize, 3)]) };
    }

    pub fn len(self: Data) usize {
        return switch (self) {
            inline else => |pixels| pixels.len,
        };
    }
};

/// The bytes nearest to halves. OWNED.
pub fn bytesOf(allocator: std.mem.Allocator, data: Data) std.mem.Allocator.Error![]u8 {
    const out = try allocator.alloc(u8, data.len() * 4);
    for (image_sources.asPixels(out), data.halves) |*pixel, half| for (pixel, half) |*byte, number| {
        byte.* = byteOf(number);
    };
    return out;
}

/// Halves from one space to another, one colour after the other.
pub const Exact = struct {
    from: Space,
    to: Space,
    last: [3]f32 = @splat(0),
    was: [3]f32 = @splat(0),

    pub fn of(self: *Exact, channels: [3]f32) [3]f32 {
        if (self.from == self.to) return channels;
        if (!std.mem.eql(f32, &channels, &self.last)) {
            self.last = channels;
            self.was = converted(self.from, self.to, channels);
        }
        return self.was;
    }
};

test "a colour of one space is itself in the other, and what the other has not is its nearest" {
    // CSS Color 4 10.1's own: the red of display-p3 is beyond every one of sRGB, and that of sRGB a paler one there.
    var to_p3 = Converter.init(.srgb, .display_p3).?;
    try std.testing.expectEqual([4]u8{ 234, 51, 35, 255 }, to_p3.straight(.{ 255, 0, 0, 255 }));
    var to_srgb = Converter.init(.display_p3, .srgb).?;
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 200 }, to_srgb.straight(.{ 255, 0, 0, 200 }));
    try std.testing.expectEqual(null, Converter.init(.srgb, .srgb));
    const red = converted(.display_p3, .srgb, .{ 1, 0, 0 });
    try std.testing.expect(red[0] > 1.09 and red[1] < -0.2 and red[2] < -0.1);
    // Grey is grey everywhere, and there and back a colour of both is what it was.
    for (0..256) |byte| {
        const grey: [4]u8 = .{ @intCast(byte), @intCast(byte), @intCast(byte), 255 };
        try std.testing.expectEqual(grey, to_p3.straight(grey));
    }
}

test "the tables say what the curves do, to a byte" {
    var prng = std.Random.DefaultPrng.init(717);
    const random = prng.random();
    const spaces = [_]Space{ .srgb, .srgb_linear, .display_p3, .display_p3_linear };
    for (spaces) |from| for (spaces) |to| {
        var converter = Converter.init(from, to) orelse continue;
        for (0..2000) |_| {
            const p: [4]u8 = .{ random.int(u8), random.int(u8), random.int(u8), 255 };
            const exact = converted(from, to, .{ numberOf(p[0]), numberOf(p[1]), numberOf(p[2]) });
            const got = converter.straight(p);
            for (exact, got[0..3]) |want, byte| try std.testing.expect(@abs(@as(i32, byteOf(want)) - byte) <= 1);
        }
    };
}

test "a multiplied pixel is divided, converted and multiplied again" {
    var pixels = [_][4]u8{ .{ 128, 0, 0, 128 }, .{ 0, 0, 0, 0 }, .{ 255, 255, 255, 255 }, .{ 128, 0, 0, 128 } };
    var converter = Converter.init(.srgb, .display_p3).?;
    converter.all(&pixels, .premultiplied);
    try std.testing.expectEqual([4]u8{ 117, 26, 18, 128 }, pixels[0]);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, pixels[1]);
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pixels[2]);
    try std.testing.expectEqual(pixels[0], pixels[3]);
}
