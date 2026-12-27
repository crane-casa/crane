//! The pixels of a bitmap and how one colour goes over another. A pixel is four bytes, red, green, blue and alpha, the first three multiplied with the last, read as one
//! `u32`; so a canvas has them. In between, a colour has sixteen bits for each part, so that a thin edge of a see-through box is rounded once and not three times.

const std = @import("std");
const dl = @import("display_list");

pub const Pixel = u32;
/// Some of them, wherever they are: a bitmap is somebody's bytes.
pub const Pixels = []align(1) Pixel;
pub const Read = []align(1) const Pixel;

pub fn alloc(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Pixels {
    return allocator.alignedAlloc(Pixel, .@"1", count);
}

/// So many pixels at once.
const some = 4;
const Bytes = @Vector(4 * some, u8);
const Wide = @Vector(4 * some, u16);
const Double = @Vector(4 * some, u32);

/// A colour in sixteen bits for each part, multiplied with its alpha.
pub const Solid = struct {
    parts: [4]u16,

    pub fn of(color: dl.Color, opacity: f32) Solid {
        const alpha = std.math.clamp(color.alpha, 0, 1) * std.math.clamp(opacity, 0, 1);
        const part = struct {
            fn part(of_: f32, by: f32) u16 {
                return @intFromFloat(@round(std.math.clamp(of_, 0, 1) * by * 65535));
            }
        }.part;
        return .{ .parts = .{ part(color.red, alpha), part(color.green, alpha), part(color.blue, alpha), part(1, alpha) } };
    }

    pub fn isOpaque(self: Solid) bool {
        return self.parts[3] == 65535;
    }

    pub fn isNothing(self: Solid) bool {
        return self.parts[3] == 0;
    }

    pub fn pixel(self: Solid) Pixel {
        var out: [4]u8 = undefined;
        for (&out, self.parts) |*to, part| to.* = @intCast((@as(u32, part) + 128 - (part >> 8)) >> 8);
        return @bitCast(out);
    }

    /// So much of it: 255 is all.
    pub fn times(self: Solid, amount: u8) Solid {
        var out: Solid = undefined;
        for (&out.parts, self.parts) |*to, part| to.* = @intCast((@as(u32, part) * amount + 127) / 255);
        return out;
    }
};

inline fn wide(bytes: Bytes) Wide {
    // 0 to 255 as 0 to 65535.
    return @as(Wide, bytes) * @as(Wide, @splat(257));
}

inline fn narrow(v: Wide) Bytes {
    return @truncate((v - (v >> @splat(8)) + @as(Wide, @splat(128))) >> @splat(8));
}

inline fn product(a: Wide, b: Wide) Wide {
    return @truncate((@as(Double, a) * @as(Double, b)) >> @splat(16));
}

inline fn alphaOf(v: Wide) Wide {
    return @shuffle(u16, v, undefined, blk: {
        var at: [4 * some]i32 = undefined;
        for (&at, 0..) |*to, i| to.* = @divFloor(i, 4) * 4 + 3;
        break :blk at;
    });
}

/// A number for each pixel, for each of its parts.
inline fn eachOf(amounts: @Vector(some, u8)) Wide {
    const spread: Bytes = @shuffle(u8, amounts, undefined, blk: {
        var at: [4 * some]i32 = undefined;
        for (&at, 0..) |*to, i| to.* = @divFloor(i, 4);
        break :blk at;
    });
    return wide(spread);
}

inline fn over(under: Wide, color: Wide) Wide {
    return color +| product(under, ~alphaOf(color));
}

inline fn load(from: *align(1) const [some]Pixel) Bytes {
    return @bitCast(from.*);
}

inline fn store(to: *align(1) [some]Pixel, bytes: Bytes) void {
    to.* = @bitCast(bytes);
}

/// All of `row` is `pixel`.
pub fn set(row: Pixels, pixel: Pixel) void {
    const each: Bytes = @bitCast(@as([some]Pixel, @splat(pixel)));
    var i: usize = 0;
    while (i + 4 * some <= row.len) : (i += 4 * some) inline for (0..4) |k| store(row[i + k * some ..][0..some], each);
    while (i + some <= row.len) : (i += some) store(row[i..][0..some], each);
    for (row[i..]) |*to| to.* = pixel;
}

/// `color` over all of `row`.
pub fn fill(row: Pixels, color: Solid) void {
    if (color.isNothing()) return;
    if (color.isOpaque()) return set(row, color.pixel());
    const c: Wide = std.simd.repeat(4 * some, @as(@Vector(4, u16), color.parts));
    const rest: Wide = @splat(~color.parts[3]);
    var i: usize = 0;
    while (i + some <= row.len) : (i += some) {
        const at = row[i..][0..some];
        store(at, narrow(c +| product(wide(load(at)), rest)));
    }
    if (i == row.len) return;
    var last: [some]Pixel = @splat(0);
    @memcpy(last[0 .. row.len - i], row[i..]);
    store(&last, narrow(c +| product(wide(load(&last)), rest)));
    @memcpy(row[i..], last[0 .. row.len - i]);
}

/// `color` over `row`, so much of it at each pixel as `mask` says.
pub fn fillMasked(row: Pixels, color: Solid, mask: []const u8) void {
    if (color.isNothing()) return;
    const c: Wide = std.simd.repeat(4 * some, @as(@Vector(4, u16), color.parts));
    const whole = color.pixel();
    const is_opaque = color.isOpaque();
    var i: usize = 0;
    while (i + some <= row.len) : (i += some) {
        const amounts = mask[i..][0..some].*;
        const all: u32 = @bitCast(amounts);
        if (all == 0) continue;
        const at = row[i..][0..some];
        if (all == 0xFFFFFFFF and is_opaque) {
            at.* = @splat(whole);
            continue;
        }
        store(at, narrow(over(wide(load(at)), product(c, eachOf(amounts)))));
    }
    if (i == row.len) return;
    const n = row.len - i;
    var last: [some]Pixel = @splat(0);
    var amounts: [some]u8 = @splat(0);
    for (row[i..], mask[i..][0..n], last[0..n], amounts[0..n]) |p, a, *to, *amount| {
        to.* = p;
        amount.* = a;
    }
    store(&last, narrow(over(wide(load(&last)), product(c, eachOf(amounts)))));
    for (row[i..], last[0..n]) |*to, p| to.* = p;
}

/// The pixels of `colors` over those of `row`, all of them as much as `amount` of 65535 says, and each as `mask` does, where there is one.
pub fn put(row: Pixels, colors: Read, mask: ?[]const u8, amount: u16) void {
    std.debug.assert(row.len == colors.len);
    const each: Wide = @splat(amount);
    var i: usize = 0;
    while (i + some <= row.len) : (i += some) {
        const color = wide(load(colors[i..][0..some]));
        const at = row[i..][0..some];
        const much = if (mask) |m| product(eachOf(m[i..][0..some].*), each) else each;
        store(at, narrow(over(wide(load(at)), product(color, much))));
    }
    if (i == row.len) return;
    const n = row.len - i;
    var last: [some]Pixel = @splat(0);
    var top: [some]Pixel = @splat(0);
    var amounts: [some]u8 = @splat(255);
    @memcpy(last[0..n], row[i..]);
    @memcpy(top[0..n], colors[i..]);
    if (mask) |m| @memcpy(amounts[0..n], m[i..][0..n]);
    store(&last, narrow(over(wide(load(&last)), product(wide(load(&top)), product(eachOf(amounts), each)))));
    @memcpy(row[i..], last[0..n]);
}

/// `row` goes over into `colors`: `amount` of the way, and at each pixel as much of that as `mask` says.
pub fn between(row: Pixels, colors: Read, mask: ?[]const u8, amount: u8) void {
    for (row, colors, 0..) |*to, color, i| {
        const much = @as(f32, @floatFromInt(amount)) / 255 * if (mask) |m| @as(f32, @floatFromInt(m[i])) / 255 else 1;
        const under = exact(to.*);
        to.* = rounded(under + (exact(color) - under) * @as(Exact, @splat(much)));
    }
}

/// `a` times `b`, each a part of 255, into `out`.
pub fn both(out: []u8, a: []const u8, b: []const u8) void {
    for (out, a, b) |*to, x, y| to.* = share(x, y);
}

/// `a` times what `b` leaves of 255, into `out`.
pub fn without(out: []u8, a: []const u8, b: []const u8) void {
    for (out, a, b) |*to, x, y| to.* = share(x, 255 - y);
}

inline fn share(x: u8, y: u8) u8 {
    const v = @as(u16, x) * y + 128;
    return @intCast((v + (v >> 8)) >> 8);
}

/// Four parts from 0 to 1, multiplied with the last: what the filters and the modes count with.
pub const Exact = @Vector(4, f32);

pub inline fn exact(pixel: Pixel) Exact {
    const bytes: @Vector(4, u8) = @bitCast(pixel);
    return @as(Exact, @floatFromInt(bytes)) * @as(Exact, @splat(1.0 / 255.0));
}

pub inline fn rounded(color: Exact) Pixel {
    const n = @min(@max(color, @as(Exact, @splat(0))), @as(Exact, @splat(1))) * @as(Exact, @splat(255)) + @as(Exact, @splat(0.5));
    const whole: @Vector(4, u32) = @intFromFloat(n);
    return @bitCast(@as(@Vector(4, u8), @truncate(whole)));
}

/// `color`, multiplied with its alpha.
pub fn multiplied(color: dl.Color) Exact {
    const alpha = std.math.clamp(color.alpha, 0, 1);
    return .{ std.math.clamp(color.red, 0, 1) * alpha, std.math.clamp(color.green, 0, 1) * alpha, std.math.clamp(color.blue, 0, 1) * alpha, alpha };
}

/// The pixels as a file has them: not multiplied with alpha.
pub fn divide(pixels: Pixels) void {
    for (pixels) |*pixel| {
        const p: [4]u8 = @bitCast(pixel.*);
        const alpha: u32 = p[3];
        if (alpha == 255 or alpha == 0) continue;
        var out: [4]u8 = undefined;
        inline for (0..3) |k| out[k] = @intCast(@min(255, (@as(u32, p[k]) * 255 + alpha / 2) / alpha));
        out[3] = p[3];
        pixel.* = @bitCast(out);
    }
}

const testing = std.testing;

fn pixelOf(bytes: [4]u8) Pixel {
    return @bitCast(bytes);
}

test "a colour over a row: every length, every amount, to a half of 255" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..2000) |_| {
        const n = random.uintLessThan(usize, 14);
        var under: [14]Pixel = undefined;
        for (&under) |*p| {
            const a = random.int(u8);
            p.* = pixelOf(.{ random.uintAtMost(u8, a), random.uintAtMost(u8, a), random.uintAtMost(u8, a), a });
        }
        const color: dl.Color = .{ .red = random.float(f32), .green = random.float(f32), .blue = random.float(f32), .alpha = if (random.boolean()) 1 else random.float(f32) };
        var mask: [14]u8 = undefined;
        for (&mask) |*m| m.* = switch (random.uintLessThan(u8, 3)) {
            0 => 0,
            1 => 255,
            else => random.int(u8),
        };
        const solid: Solid = .of(color, 1);
        const c = multiplied(color);
        var row = under;
        fill(row[0..n], solid);
        for (row[0..n], under[0..n]) |got, u| try near(c + exact(u) * @as(Exact, @splat(1 - c[3])), got);
        row = under;
        fillMasked(row[0..n], solid, mask[0..n]);
        for (row[0..n], under[0..n], mask[0..n]) |got, u, m| {
            const s = c * @as(Exact, @splat(@as(f32, @floatFromInt(m)) / 255));
            try near(s + exact(u) * @as(Exact, @splat(1 - s[3])), got);
        }
        for (row[n..], under[n..]) |got, u| try testing.expectEqual(u, got);
        const amount = random.int(u16);
        row = under;
        var colors: [14]Pixel = @splat(rounded(c));
        put(row[0..n], colors[0..n], if (random.boolean()) mask[0..n] else blk: {
            mask = @splat(255);
            break :blk null;
        }, amount);
        for (row[0..n], under[0..n], mask[0..n]) |got, u, m| {
            const s = exact(colors[0]) * @as(Exact, @splat(@as(f32, @floatFromInt(m)) / 255 * @as(f32, @floatFromInt(amount)) / 65535));
            try near(s + exact(u) * @as(Exact, @splat(1 - s[3])), got);
        }
    }
}

fn near(want: Exact, got: Pixel) !void {
    const bytes: [4]u8 = @bitCast(got);
    inline for (0..4) |k| try testing.expectApproxEqAbs(want[k] * 255, @as(f32, @floatFromInt(bytes[k])), 0.52);
}

test "all of an opaque colour is that colour, and nothing of it changes nothing" {
    const color: Solid = .of(.hex(0x123456), 1);
    var row: [5]Pixel = @splat(pixelOf(.{ 200, 100, 50, 255 }));
    fillMasked(&row, color, &.{ 255, 0, 255, 0, 255 });
    try testing.expectEqualSlices(Pixel, &.{ color.pixel(), pixelOf(.{ 200, 100, 50, 255 }), color.pixel(), pixelOf(.{ 200, 100, 50, 255 }), color.pixel() }, &row);
    try testing.expectEqual(pixelOf(.{ 0x12, 0x34, 0x56, 255 }), color.pixel());
    try testing.expectEqual(color.pixel(), color.times(255).pixel());
    try testing.expect(color.times(0).isNothing());
    var half = [_]Pixel{pixelOf(.{ 100, 50, 0, 128 })};
    divide(&half);
    try testing.expectEqual(pixelOf(.{ 199, 100, 0, 128 }), half[0]);
}
