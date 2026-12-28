//! Numbers with their neighbours, weighed by a bell (Gauss): shadows, `blur()`.
//!
//! A narrow bell is summed up as it is, out to three standard deviations. A wide one goes over the numbers twice, down and up again, with two complex numbers for each column that remember what
//! was above: as much work for a wide one as for a narrow one (R. Deriche, "Recursively implementing the Gaussian and its derivatives", 1993, whose four numbers these are; of the ways that P. Getreuer
//! compares in "A Survey of Gaussian Convolution Algorithms", IPOL 2013, the nearest one for this work). It is within 1 of 10,000 of the bell. Skia, WebKit and WebRender take three means one after the other for wide ones, or a smaller picture:
//! up to 1 of 100 beside it. A very wide bell goes over a smaller picture of the numbers, the mean of some of them each, which is then read between its pixels: what is left out between two of those is less than 1 of 500.

const std = @import("std");
const hot = @import("invariant").hot;
const Allocator = std.mem.Allocator;

/// Narrower than that a bell is summed up.
const wide = 2.5;

/// A filter's bell is no wider than that, in pixels: what is so soft has no shape any more, and the sheet for it would be larger than any page. (Skia ends at 532.)
pub const widest = 500;

/// How far a bell reaches, in whole pixels.
pub fn reachOf(sigma: f64) i32 {
    return if (sigma > 0) @intFromFloat(@min(@ceil(3 * sigma), 1 << 20)) else 0;
}

/// `data` is `height` rows of `width` entries, each a number or some (`T` an `f32` or a vector of them). There is nothing around them.
pub fn blur(comptime T: type, allocator: Allocator, data: []T, width: usize, height: usize, across: f64, down: f64) Allocator.Error!void {
    if (data.len == 0 or !(across > 0 or down > 0)) return;
    // (Single numbers go eight at once: a smaller picture would save nothing.)
    const wide_by = if (T == f32) 1 else timesOf(across);
    const high_by = if (T == f32) 1 else timesOf(down);
    if (wide_by == 1 and high_by == 1) return blurAll(T, allocator, data, width, height, across, down);
    var small: Small(T) = try .of(allocator, data, width, height, wide_by, high_by);
    defer allocator.free(small.data);
    try blurAll(T, allocator, small.data, small.width, small.height, restOf(across, wide_by), restOf(down, high_by));
    try small.back(allocator, data, width, height);
}

/// How many numbers are one, so that the bell is four of those wide still.
pub fn timesOf(sigma: f64) usize {
    var out: usize = 1;
    while (sigma >= 8 * @as(f64, @floatFromInt(out)) and out < 1 << 12) out *= 2;
    return out;
}

/// How wide the bell is that is left to do, in the smaller picture's pixels: the mean of `times` numbers and what is read between two are as soft together as one of half a pixel.
pub fn restOf(sigma: f64, times: usize) f64 {
    if (times == 1) return sigma;
    const t: f64 = @floatFromInt(times);
    return @sqrt(sigma * sigma / (t * t) - 0.25);
}

/// A picture in which some numbers across and down are one, their mean.
fn Small(comptime T: type) type {
    return struct {
        data: []T,
        width: usize,
        height: usize,
        across: usize,
        down: usize,

        const Self = @This();
        const nothing: T = @splat(0);

        fn each(n: f32) callconv(hot) T {
            return @splat(n);
        }

        fn of(allocator: Allocator, from: []const T, width: usize, height: usize, across: usize, down: usize) Allocator.Error!Self {
            const out: Self = .{
                .width = (width + across - 1) / across,
                .height = (height + down - 1) / down,
                .across = across,
                .down = down,
                .data = try allocator.alloc(T, ((width + across - 1) / across) * ((height + down - 1) / down)),
            };
            @memset(out.data, nothing);
            for (0..height) |y| {
                const to = out.data[y / down * out.width ..][0..out.width];
                const row = from[y * width ..][0..width];
                if (across == 1) {
                    for (to, row) |*sum, x| sum.* += x;
                    continue;
                }
                for (to, 0..) |*sum, i| for (row[i * across .. @min(width, (i + 1) * across)]) |x| {
                    sum.* += x;
                };
            }
            const part = each(1 / @as(f32, @floatFromInt(across * down)));
            for (out.data) |*sum| sum.* *= part;
            return out;
        }

        /// As large as it was, between its pixels.
        fn back(self: *const Self, allocator: Allocator, to: []T, width: usize, height: usize) Allocator.Error!void {
            // One row between two of them, with nothing before it and after it.
            const line = try allocator.alloc(T, self.width + 2);
            defer allocator.free(line);
            line[0] = nothing;
            line[self.width + 1] = nothing;
            const parts = try allocator.alloc(f32, self.across);
            defer allocator.free(parts);
            for (parts, 0..) |*part, i| part.* = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(self.across));
            const half = self.across / 2;
            for (0..height) |y| {
                const above = y + self.down / 2;
                const j = above / self.down;
                const under = each(if (self.down == 1) 0 else (@as(f32, @floatFromInt(above % self.down)) + 0.5) / @as(f32, @floatFromInt(self.down)));
                // (`j` counts from the row before the first.)
                const own = line[1..][0..self.width];
                if (self.down == 1) {
                    @memcpy(own, self.data[y * self.width ..][0..self.width]);
                } else if (j == 0) {
                    for (own, self.data[0..self.width]) |*o, b| o.* = b * under;
                } else if (j == self.height) {
                    for (own, self.data[(j - 1) * self.width ..][0..self.width]) |*o, a| o.* = a - a * under;
                } else for (own, self.data[(j - 1) * self.width ..][0..self.width], self.data[j * self.width ..][0..self.width]) |*o, a, b| {
                    o.* = a + (b - a) * under;
                }
                const row = to[y * width ..][0..width];
                if (self.across == 1) {
                    @memcpy(row, own);
                    continue;
                }
                var x: usize = 0;
                var i: usize = 0;
                var first = half;
                while (x < width) {
                    const a = line[i];
                    const more = line[i + 1] - a;
                    const count = @min(self.across - first, width - x);
                    for (row[x..][0..count], parts[first..][0..count]) |*o, part| o.* = a + more * each(part);
                    x += count;
                    i += 1;
                    first = 0;
                }
            }
        }
    };
}

fn blurAll(comptime T: type, allocator: Allocator, data: []T, width: usize, height: usize, across: f64, down: f64) Allocator.Error!void {
    const other = try allocator.alloc(T, data.len);
    defer allocator.free(other);
    const each = @sizeOf(T) / @sizeOf(f32);
    if (down > 0) {
        try columns(allocator, floats(T, data), floats(T, other), width * each, down);
        if (!(across > 0)) return @memcpy(data, other);
    } else @memcpy(other, data);
    turn(T, other, data, width, height);
    try columns(allocator, floats(T, data), floats(T, other), height * each, across);
    turn(T, other, data, height, width);
}

fn floats(comptime T: type, data: []T) []f32 {
    return @as([*]f32, @ptrCast(data.ptr))[0 .. data.len * (@sizeOf(T) / @sizeOf(f32))];
}

/// Rows become columns.
fn turn(comptime T: type, from: []const T, to: []T, width: usize, height: usize) void {
    const block = 16;
    var y0: usize = 0;
    while (y0 < height) : (y0 += block) {
        var x0: usize = 0;
        while (x0 < width) : (x0 += block) {
            for (y0..@min(height, y0 + block)) |y| for (x0..@min(width, x0 + block)) |x| {
                to[x * height + y] = from[y * width + x];
            };
        }
    }
}

const Some = @Vector(8, f32);

fn all(n: f32) callconv(hot) Some {
    return @splat(n);
}

/// Each of the `long` columns of `from` by itself, into `to`.
fn columns(allocator: Allocator, from: []const f32, to: []f32, long: usize, sigma: f64) Allocator.Error!void {
    if (sigma < wide) return summed(from, to, long, sigma);
    const rows = from.len / long;
    // The bell for x from 0 on as two waves that fade: a cos(w x / s) + b sin(w x / s), times e^(-l x / s).
    const waves = [2][4]f64{ .{ 1.680, 3.735, 1.783, 0.6318 }, .{ -0.6803, -0.2598, 1.723, 1.997 } };
    var steps: [2][2]f64 = undefined;
    var sum: f64 = 0;
    for (waves, &steps) |wave, *step| {
        const fade = @exp(-wave[2] / sigma);
        step.* = .{ fade * @cos(wave[3] / sigma), fade * @sin(wave[3] / sigma) };
        // All of it, both ways, with the middle once: 2 Re(c / (1 - p)) - Re(c), c = a - b i.
        const x = 1 - step[0];
        const y = -step[1];
        sum += 2 * (wave[0] * x - wave[1] * y) / (x * x + y * y) - wave[0];
    }
    const state = try allocator.alloc(f32, long * 4);
    defer allocator.free(state);
    const wave = Waves{
        .step = .{ @floatCast(steps[0][0]), @floatCast(steps[0][1]), @floatCast(steps[1][0]), @floatCast(steps[1][1]) },
        .part = .{ @floatCast(waves[0][0] / sum), @floatCast(waves[0][1] / sum), @floatCast(waves[1][0] / sum), @floatCast(waves[1][1] / sum) },
    };
    @memset(state, 0);
    for (0..rows) |y| wave.row(false, state, from[y * long ..][0..long], to[y * long ..][0..long]);
    @memset(state, 0);
    var y = rows;
    while (y > 0) {
        y -= 1;
        wave.row(true, state, from[y * long ..][0..long], to[y * long ..][0..long]);
    }
}

const Waves = struct {
    step: [4]f32,
    part: [4]f32,

    /// One row further. On the way back what was passed is added, and the row itself after that: the middle counts once.
    fn row(self: *const Waves, comptime is_back: bool, state: []f32, from: []const f32, to: []f32) void {
        const long = from.len;
        const a = state[0..long];
        const b = state[long..][0..long];
        const c = state[2 * long ..][0..long];
        const d = state[3 * long ..][0..long];
        var i: usize = 0;
        while (i + 8 <= long) : (i += 8) self.some(Some, is_back, a[i..][0..8], b[i..][0..8], c[i..][0..8], d[i..][0..8], from[i..][0..8], to[i..][0..8]);
        while (i < long) : (i += 1) self.some(@Vector(1, f32), is_back, a[i..][0..1], b[i..][0..1], c[i..][0..1], d[i..][0..1], from[i..][0..1], to[i..][0..1]);
    }

    fn some(self: *const Waves, comptime V: type, comptime is_back: bool, a: anytype, b: anytype, c: anytype, d: anytype, from: anytype, to: anytype) callconv(hot) void {
        const p = &self.step;
        const q = &self.part;
        const splat = struct {
            fn splat(n: f32) callconv(hot) V {
                return @splat(n);
            }
        }.splat;
        const x: V = from.*;
        const a0: V = a.*;
        const b0: V = b.*;
        const c0: V = c.*;
        const d0: V = d.*;
        // z becomes p z + x: first the turn of what was, which is all that the way back adds.
        const a1 = a0 * splat(p[0]) - b0 * splat(p[1]);
        const b1 = a0 * splat(p[1]) + b0 * splat(p[0]);
        const c1 = c0 * splat(p[2]) - d0 * splat(p[3]);
        const d1 = c0 * splat(p[3]) + d0 * splat(p[2]);
        const before = a1 * splat(q[0]) + b1 * splat(q[1]) + c1 * splat(q[2]) + d1 * splat(q[3]);
        to.* = if (is_back) @as(V, to.*) + before else before + x * splat(q[0] + q[2]);
        a.* = a1 + x;
        b.* = b1;
        c.* = c1 + x;
        d.* = d1;
    }
};

/// What a narrow bell has at 0, 1 and so on, the sum of which is 1 both ways. The count of them is `reachOf` and one more.
pub fn weigh(sigma: f64, out: []f32) void {
    var sum: f64 = 0;
    for (0..out.len) |i| {
        const x: f64 = @floatFromInt(i);
        sum += @exp(-x * x / (2 * sigma * sigma)) * @as(f64, if (i == 0) 1 else 2);
    }
    for (out, 0..) |*w, i| {
        const x: f64 = @floatFromInt(i);
        w.* = @floatCast(@exp(-x * x / (2 * sigma * sigma)) / sum);
    }
}

fn summed(from: []const f32, to: []f32, long: usize, sigma: f64) void {
    var room: [16]f32 = undefined;
    const reach: usize = @intCast(reachOf(sigma));
    const weights = room[0 .. reach + 1];
    weigh(sigma, weights);
    const rows = from.len / long;
    for (0..rows) |y| {
        const out = to[y * long ..][0..long];
        for (out, from[y * long ..][0..long]) |*o, x| o.* = x * weights[0];
        for (weights[1..], 1..) |w, k| {
            if (y >= k and y + k < rows) {
                for (out, from[(y - k) * long ..][0..long], from[(y + k) * long ..][0..long]) |*o, p, q| o.* += (p + q) * w;
            } else if (y >= k or y + k < rows) {
                for (out, from[(if (y >= k) y - k else y + k) * long ..][0..long]) |*o, p| o.* += p * w;
            }
        }
    }
}

test "a bell of any width, held to the sum that it is" {
    const testing = std.testing;
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for ([_]f64{ 0.3, 1, 2.4, 2.6, 4, 7.9, 8, 9.5, 16, 30, 120 }) |sigma| {
        const n = 1000;
        var data: [n]f32 = @splat(0);
        // Pieces of black and white, as edges have them, with room around them for what goes out.
        const room: usize = @min(n / 2 - 100, @as(usize, @intCast(reachOf(sigma))) + 32);
        var value: f32 = 1;
        for (data[room .. n - room]) |*to| {
            if (random.uintLessThan(u8, 12) == 0) value = 1 - value;
            to.* = value;
        }
        const before = data;
        const is_down = random.boolean();
        var four: [n]@Vector(4, f32) = undefined;
        for (&four, data) |*to, x| to.* = @splat(x);
        try blur(f32, allocator, &data, if (is_down) 1 else n, if (is_down) n else 1, if (is_down) 0 else sigma, if (is_down) sigma else 0);
        try blur(@Vector(4, f32), allocator, &four, if (is_down) 1 else n, if (is_down) n else 1, if (is_down) 0 else sigma, if (is_down) sigma else 0);
        const reach: usize = @intFromFloat(@ceil(5 * sigma));
        var whole: f64 = 0;
        for (0..2 * reach + 1) |k| whole += bell(@as(f64, @floatFromInt(k)) - @as(f64, @floatFromInt(reach)), sigma);
        for (data, four, 0..) |got, also, i| {
            var sum: f64 = 0;
            for (before, 0..) |x, j| sum += x * bell(@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(j)), sigma);
            try testing.expectApproxEqAbs(sum / whole, got, 0.003);
            // (Of a wide one over a smaller picture pieces of a pixel or two are the least sure: two of 255.)
            try testing.expectApproxEqAbs(sum / whole, also[1], 0.008);
        }
    }
}

fn bell(x: f64, sigma: f64) f64 {
    return @exp(-x * x / (2 * sigma * sigma));
}

test "both ways, and four numbers at once" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const width = 21;
    const height = 33;
    var one: [width * height]f32 = @splat(0);
    var four: [width * height]@Vector(4, f32) = @splat(@splat(0));
    one[16 * width + 10] = 1;
    four[16 * width + 10] = .{ 1, 2, 0, 4 };
    try blur(f32, allocator, &one, width, height, 2, 3);
    try blur(@Vector(4, f32), allocator, &four, width, height, 2, 3);
    for (one, four, 0..) |x, v, i| {
        const across = @as(f64, @floatFromInt(i % width)) - 10;
        const down = @as(f64, @floatFromInt(i / width)) - 16;
        try testing.expectApproxEqAbs(bell(across, 2) * bell(down, 3) / (2 * std.math.pi * 6), x, 1e-4);
        inline for ([4]f32{ 1, 2, 0, 4 }, 0..) |times, k| try testing.expectApproxEqAbs(x * times, v[k], 1e-6);
    }
}
