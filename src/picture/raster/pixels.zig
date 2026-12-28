//! The pixels of a bitmap and how one colour goes over another. A pixel is four bytes, red, green, blue and alpha, the first three multiplied with the last, read as one
//! `u32`; so a canvas has them. In between, a colour has sixteen bits for each part, so that a thin edge of a see-through box is rounded once and not three times.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const dl = @import("display_list");

pub const Pixel = u32;
/// Some of them, wherever they are: a bitmap is somebody's bytes.
pub const Pixels = []align(1) Pixel;
pub const Read = []align(1) const Pixel;

pub fn alloc(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Pixels {
    return allocator.alignedAlloc(Pixel, .@"1", count);
}

/// The same with nothing in them, not even the pattern that a build with checks writes over new memory: a sheet as large as the window has something in a corner of it most often, and
/// clears each part of itself when that is first drawn on (sheets.zig). `freeUnfilled` gives them back.
pub fn allocUnfilled(allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!Pixels {
    if (count == 0) return &.{};
    const len = std.math.mul(usize, count, @sizeOf(Pixel)) catch return error.OutOfMemory;
    const bytes = allocator.rawAlloc(len, .@"16", @returnAddress()) orelse return error.OutOfMemory;
    return @as([*]align(1) Pixel, @ptrCast(bytes))[0..count];
}

pub fn freeUnfilled(allocator: std.mem.Allocator, all: Pixels) void {
    if (all.len != 0) allocator.rawFree(std.mem.sliceAsBytes(all), .@"16", @returnAddress());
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

// (A release checks its sums. None of these can go over: so they are said to wrap, and rows are read in pieces of one length, each of which is asked for once.)

fn wide(bytes: Bytes) callconv(hot) Wide {
    // 0 to 255 as 0 to 65535.
    return @as(Wide, bytes) *% @as(Wide, @splat(257));
}

fn narrow(v: Wide) callconv(hot) Bytes {
    return @truncate((v -% (v >> @splat(8)) +% @as(Wide, @splat(128))) >> @splat(8));
}

fn product(a: Wide, b: Wide) callconv(hot) Wide {
    return @truncate((@as(Double, a) *% @as(Double, b)) >> @splat(16));
}

fn alphaOf(v: Wide) callconv(hot) Wide {
    return @shuffle(u16, v, undefined, blk: {
        var at: [4 * some]i32 = undefined;
        for (&at, 0..) |*to, i| to.* = @divFloor(i, 4) * 4 + 3;
        break :blk at;
    });
}

/// A number for each pixel, for each of its parts.
fn eachOf(amounts: @Vector(some, u8)) callconv(hot) Wide {
    const spread: Bytes = @shuffle(u8, amounts, undefined, blk: {
        var at: [4 * some]i32 = undefined;
        for (&at, 0..) |*to, i| to.* = @divFloor(i, 4);
        break :blk at;
    });
    return wide(spread);
}

fn over(under: Wide, color: Wide) callconv(hot) Wide {
    return color +| product(under, ~alphaOf(color));
}

/// `row` in pieces of `count`, but for what is left over at its end.
fn pieces(comptime count: usize, row: Pixels) callconv(hot) []align(1) [count]Pixel {
    return @as([*]align(1) [count]Pixel, @ptrCast(row.ptr))[0 .. row.len / count];
}

fn piecesRead(comptime T: type, comptime count: usize, row: []align(1) const T) callconv(hot) []align(1) const [count]T {
    return @as([*]align(1) const [count]T, @ptrCast(row.ptr))[0 .. row.len / count];
}

/// How many are in whole pieces.
fn whole(comptime count: usize, len: usize) callconv(hot) usize {
    return len - len % count;
}

/// All of `row` is `pixel`.
pub fn set(row: Pixels, pixel: Pixel) void {
    if (row.len < some) {
        for (row) |*to| to.* = pixel;
        return;
    }
    const each: [some]Pixel = @splat(pixel);
    for (pieces(4 * some, row)) |*piece| piece.* = @bitCast([4][some]Pixel{ each, each, each, each });
    const rest = row[whole(4 * some, row.len)..];
    for (pieces(some, rest)) |*piece| piece.* = each;
    // What is left is in the last piece that ends with the row: some of its pixels get the same twice.
    row[row.len - some ..][0..some].* = each;
}

/// `color` over all of `row`.
pub fn fill(row: Pixels, color: Solid) void {
    if (color.isNothing()) return;
    if (color.isOpaque()) return set(row, color.pixel());
    const c: Wide = std.simd.repeat(4 * some, @as(@Vector(4, u16), color.parts));
    const rest: Wide = @splat(~color.parts[3]);
    for (pieces(some, row)) |*piece| piece.* = @bitCast(narrow(c +| product(wide(@bitCast(piece.*)), rest)));
    for (row[whole(some, row.len)..]) |*to| to.* = overOne(to.*, color.parts);
}

/// The same for `rows` rows of `width` pixels each, which stand `stride` from one another in `to`; that ends with the last of them.
pub fn fillBlock(to: Pixels, stride: usize, width: usize, rows: usize, color: Solid) void {
    if (to.len == 0 or color.isNothing()) return;
    invariant.assert(width <= stride and to.len == (rows - 1) * stride + width, @src());
    const first = to.ptr;
    // (Each row is within `to`, as was just asked: a thin side of a box is one pixel in each of many rows.)
    if (width == 1) {
        const is_opaque = color.isOpaque();
        const pixel = color.pixel();
        for (0..rows) |i| {
            const one = &first[i * stride];
            one.* = if (is_opaque) pixel else overOne(one.*, color.parts);
        }
        return;
    }
    if (color.isOpaque()) {
        const pixel = color.pixel();
        for (0..rows) |i| set(first[i * stride ..][0..width], pixel);
        return;
    }
    for (0..rows) |i| fill(first[i * stride ..][0..width], color);
}

/// One pixel with a colour over it.
fn overOne(under: Pixel, color: @Vector(4, u16)) callconv(hot) Pixel {
    const Four = @Vector(4, u32);
    const u = @as(Four, @as(@Vector(4, u8), @bitCast(under))) *% @as(Four, @splat(257));
    const rest: Four = @splat(65535 - @as(u32, color[3]));
    const out = @as(Four, color) +% ((u *% rest) >> @splat(16));
    const bytes: @Vector(4, u8) = @truncate((out -% (out >> @splat(8)) +% @as(Four, @splat(128))) >> @splat(8));
    return @bitCast(bytes);
}

/// So much of a colour, of 65535.
fn timesOne(color: @Vector(4, u16), amount: u32) callconv(hot) @Vector(4, u16) {
    return @truncate((@as(@Vector(4, u32), color) *% @as(@Vector(4, u32), @splat(amount))) >> @splat(16));
}

/// `color` over `row`, so much of it at each pixel as `mask` says.
pub fn fillMasked(row: Pixels, color: Solid, mask: []const u8) callconv(hot) void {
    if (color.isNothing()) return;
    const c: Wide = std.simd.repeat(4 * some, @as(@Vector(4, u16), color.parts));
    const all_of_it = color.pixel();
    const is_opaque = color.isOpaque();
    for (pieces(some, row), piecesRead(u8, some, mask)) |*piece, amounts| {
        const all: u32 = @bitCast(amounts);
        if (all == 0) continue;
        if (all == 0xFFFFFFFF and is_opaque) {
            piece.* = @splat(all_of_it);
            continue;
        }
        piece.* = @bitCast(narrow(over(wide(@bitCast(piece.*)), product(c, eachOf(amounts)))));
    }
    const done = whole(some, row.len);
    if (done == row.len) return;
    if (done != 0) {
        // The last piece begins among those that are done, which get nothing more.
        const amounts: @Vector(some, u8) = mask[row.len - some ..][0..some].*;
        const places: @Vector(some, usize) = std.simd.iota(usize, some);
        const own = @select(u8, places >= @as(@Vector(some, usize), @splat(some - (row.len - done))), amounts, @as(@Vector(some, u8), @splat(0)));
        const piece = row[row.len - some ..][0..some];
        piece.* = @bitCast(narrow(over(wide(@bitCast(piece.*)), product(c, eachOf(own)))));
        return;
    }
    for (row, mask) |*to, amount| {
        if (amount == 0) continue;
        to.* = if (amount == 255 and is_opaque) all_of_it else overOne(to.*, timesOne(color.parts, @as(u32, amount) * 257));
    }
}

/// A letter: `rows` rows of `width` pixels each, whose masks stand `mask_stride` from one another as the pixels do `stride`.
pub fn stamp(to: Pixels, stride: usize, color: Solid, mask: []const u8, mask_stride: usize, width: usize, rows: usize) void {
    var row = to;
    var amounts = mask;
    for (1..rows + 1) |i| {
        fillMasked(row[0..width], color, amounts[0..width]);
        if (i == rows) return;
        row = row[stride..];
        amounts = amounts[mask_stride..];
    }
}

/// The pixels of `colors` over those of `row`, all of them as much as `amount` of 65535 says, and each as `mask` does, where there is one.
pub fn put(row: Pixels, colors: Read, mask: ?[]const u8, amount: u16) void {
    const each: Wide = @splat(amount);
    const done = whole(some, row.len);
    if (mask) |m| {
        for (pieces(some, row), piecesRead(Pixel, some, colors), piecesRead(u8, some, m)) |*piece, color, amounts| {
            if (@as(u32, @bitCast(amounts)) == 0 or @as(u128, @bitCast(color)) == 0) continue;
            piece.* = @bitCast(narrow(over(wide(@bitCast(piece.*)), product(wide(@bitCast(color)), product(eachOf(amounts), each)))));
        }
        for (row[done..], colors[done..], m[done..]) |*to, color, own| putOne(to, color, @as(u32, own) * 257 * amount >> 16);
        return;
    }
    const is_whole = amount == 65535;
    for (pieces(some, row), piecesRead(Pixel, some, colors)) |*piece, color| {
        // Most of a sheet is empty, and most of what is not hides what is under it.
        if (@as(u128, @bitCast(color)) == 0) continue;
        if (is_whole and isOpaque(@reduce(.And, @as(@Vector(some, u32), color)))) {
            piece.* = color;
            continue;
        }
        piece.* = @bitCast(narrow(over(wide(@bitCast(piece.*)), product(wide(@bitCast(color)), each))));
    }
    for (row[done..], colors[done..]) |*to, color| putOne(to, color, amount);
}

fn putOne(to: *align(1) Pixel, color: Pixel, much: u32) callconv(hot) void {
    const c = @as(@Vector(4, u16), @as(@Vector(4, u8), @bitCast(color))) *% @as(@Vector(4, u16), @splat(257));
    to.* = overOne(to.*, timesOne(c, much));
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

fn share(x: u8, y: u8) callconv(hot) u8 {
    const v = @as(u16, x) *% y +% 128;
    return @truncate((v +% (v >> 8)) >> 8);
}

/// Four parts from 0 to 1, multiplied with the last: what the filters and the modes count with.
pub const Exact = @Vector(4, f32);

pub fn exact(pixel: Pixel) callconv(hot) Exact {
    const bytes: @Vector(4, u8) = @bitCast(pixel);
    return @as(Exact, @floatFromInt(bytes)) * @as(Exact, @splat(1.0 / 255.0));
}

pub fn rounded(color: Exact) callconv(hot) Pixel {
    return narrowed(@min(@max(color, @as(Exact, @splat(0))), @as(Exact, @splat(1))) * @as(Exact, @splat(255)));
}

/// Parts from 0 to 255 as a pixel, each rounded: what is added has no bits left for less than 1, so that the whole number stands in the lowest ones.
pub fn narrowed(parts: Exact) callconv(hot) Pixel {
    const bits: @Vector(4, u32) = @bitCast(parts + @as(Exact, @splat(8388608)));
    return @bitCast(@as(@Vector(4, u8), @truncate(bits)));
}

/// The same for one part, of 0 to 1.
pub fn byteOf(part: f32) callconv(hot) u8 {
    return @truncate(@as(u32, @bitCast(@min(@max(part, 0), 1) * 255 + 8388608)));
}

/// The same for some at once.
pub fn bytesOf(comptime count: usize, parts: @Vector(count, f32)) callconv(hot) [count]u8 {
    const V = @Vector(count, f32);
    const bits: @Vector(count, u32) = @bitCast(@min(@max(parts, @as(V, @splat(0))), @as(V, @splat(1))) * @as(V, @splat(255)) + @as(V, @splat(8388608)));
    return @as(@Vector(count, u8), @truncate(bits));
}

/// `color`, multiplied with its alpha.
pub fn multiplied(color: dl.Color) Exact {
    const alpha = std.math.clamp(color.alpha, 0, 1);
    return .{ std.math.clamp(color.red, 0, 1) * alpha, std.math.clamp(color.green, 0, 1) * alpha, std.math.clamp(color.blue, 0, 1) * alpha, alpha };
}

/// The pixels as a file has them: not multiplied with alpha.
pub fn divide(all: Pixels) void {
    const many = 16;
    for (pieces(many, all)) |*piece| {
        // Nearly every picture is see-through nowhere.
        if (isOpaque(@reduce(.And, @as(@Vector(many, u32), piece.*)))) continue;
        for (piece) |*pixel| pixel.* = divided(pixel.*);
    }
    for (all[whole(many, all.len)..]) |*pixel| pixel.* = divided(pixel.*);
}

fn isOpaque(pixel: Pixel) bool {
    const p: [4]u8 = @bitCast(pixel);
    return p[3] == 255;
}

fn divided(pixel: Pixel) Pixel {
    const p: [4]u8 = @bitCast(pixel);
    const alpha: u32 = p[3];
    if (alpha == 255 or alpha == 0) return pixel;
    var out: [4]u8 = undefined;
    inline for (0..3) |k| out[k] = @intCast(@min(255, (@as(u32, p[k]) * 255 + alpha / 2) / alpha));
    out[3] = p[3];
    return @bitCast(out);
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
