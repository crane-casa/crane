//! The pixels of a picture where they come to lie: as large as it is, larger - between its pixels, or the nearest of them -, smaller - all those that a pixel has in it -, straight or aslant.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const Allocator = std.mem.Allocator;
const Exact = pixels.Exact;
const Pixel = pixels.Pixel;
const Matrix = geometry.Matrix;
const Box = geometry.Box;
const P = geometry.P;

/// A picture of which a part is drawn.
pub const Source = struct {
    /// `width * height * 4` bytes: red, green, blue, alpha.
    bytes: []const u8,
    width: u32,
    height: u32,
    /// Whether the colours are multiplied with alpha already (a canvas's), and whether nothing is see-through.
    is_multiplied: bool = false,
    is_opaque: bool = false,
    /// In its pixels.
    part: dl.Rect,

    pub fn of(image: *const dl.Image, part: dl.Rect) Source {
        return .{ .bytes = image.pixels, .width = image.width, .height = image.height, .is_opaque = image.is_opaque, .part = part };
    }

    /// The first and the last of its columns that are asked for, and of its rows: past them it is as they are.
    fn columns(self: *const Source) [2]i32 {
        return ends(self.part.x, self.part.width, self.width);
    }

    fn rows(self: *const Source) [2]i32 {
        return ends(self.part.y, self.part.height, self.height);
    }

    fn ends(from: f32, length: f32, size: u32) [2]i32 {
        const most: f64 = @floatFromInt(size - 1);
        const first = std.math.clamp(@floor(@as(f64, from)), 0, most);
        const last = std.math.clamp(@ceil(@as(f64, from) + length) - 1, first, most);
        return .{ @intFromFloat(first), @intFromFloat(last) };
    }

    inline fn bytesAt(self: *const Source, x: i32, y: i32) [4]u8 {
        return self.bytes[(@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))) * 4 ..][0..4].*;
    }

    /// One pixel, multiplied with its alpha, 0 to 255.
    inline fn at(self: *const Source, x: i32, y: i32) Exact {
        return self.partsOf(self.bytesAt(x, y));
    }

    inline fn partsOf(self: *const Source, bytes: [4]u8) Exact {
        const parts: Exact = @floatFromInt(@as(@Vector(4, u8), bytes));
        if (self.is_opaque or self.is_multiplied or bytes[3] == 255) return parts;
        const alpha = parts[3] * (1.0 / 255.0);
        return parts * Exact{ alpha, alpha, alpha, 1 };
    }

    inline fn pixelAt(self: *const Source, x: i32, y: i32) Pixel {
        const bytes = self.bytesAt(x, y);
        if (self.is_opaque or self.is_multiplied or bytes[3] == 255) return @bitCast(bytes);
        return narrow(self.partsOf(bytes));
    }
};

inline fn narrow(parts: Exact) Pixel {
    const whole: @Vector(4, i32) = @intFromFloat(parts + @as(Exact, @splat(0.5)));
    return @bitCast(@as(@Vector(4, u8), @intCast(whole)));
}

/// A picture that lies straight: each row of it is a row of the picture made shorter or longer, or some of them together.
pub const Straight = struct {
    source: Source,
    sampling: dl.Sampling,
    /// Of each pixel across from `left` on, and of each down from `top` on: which of the picture's it has in it, and how much of each.
    left: i32,
    top: i32,
    across: Taps,
    down: Taps,
    /// Whether it is as large as the picture and on whole pixels: then column 0 is `first_x`, row 0 `first_y`.
    is_copy: bool,
    /// The picture's rows that were made as long as the target is, the last two; and what is summed up.
    lines: [2]struct { row: i32 = -1, parts: []Exact = &.{} } = .{ .{}, .{} },
    older: u1 = 0,
    sum: []Exact = &.{},

    /// How the pixels of `box` see `source`, whose part `target` is on: left, top, right, bottom in pixels, of which left may be right of right, and top under bottom. All it needs is `scratch`'s.
    pub fn init(scratch: Allocator, source: Source, target: [4]f64, box: Box, sampling: dl.Sampling) Allocator.Error!Straight {
        const across: Taps = try .init(scratch, source.part.x, source.part.width, target[0], target[2], box.left, box.width(), source.columns(), sampling);
        const down: Taps = try .init(scratch, source.part.y, source.part.height, target[1], target[3], box.top, box.height(), source.rows(), sampling);
        var out: Straight = .{ .source = source, .sampling = sampling, .left = box.left, .top = box.top, .across = across, .down = down, .is_copy = across.is_copy and down.is_copy };
        if (!out.is_copy and !(across.is_nearest and down.is_nearest)) {
            for (&out.lines) |*kept| kept.parts = try scratch.alloc(Exact, box.width());
            out.sum = try scratch.alloc(Exact, box.width());
        }
        return out;
    }

    /// The pixels from `x` on in the row `y`, in `out` or where they are.
    pub fn row(self: *Straight, y: i32, x: i32, out: pixels.Pixels) pixels.Read {
        const first: usize = @intCast(x - self.left);
        const below: usize = @intCast(y - self.top);
        const source = &self.source;
        if (self.is_copy or (self.across.is_nearest and self.down.is_nearest)) {
            const from = self.down.first[below];
            if (self.is_copy) {
                const start = (@as(usize, @intCast(from)) * source.width + @as(usize, @intCast(self.across.first[first]))) * 4;
                const bytes = source.bytes[start..][0 .. out.len * 4];
                @memcpy(std.mem.sliceAsBytes(out), bytes);
                if (!source.is_opaque and !source.is_multiplied) for (out) |*to| {
                    const own: [4]u8 = @bitCast(to.*);
                    if (own[3] != 255) to.* = narrow(source.partsOf(own));
                };
                return out;
            }
            for (out, self.across.first[first..][0..out.len]) |*to, column| to.* = source.pixelAt(column, from);
            return out;
        }
        const down = self.down.of(below);
        if (down.weights.len == 1) {
            for (out, self.line(down.first)[first..][0..out.len]) |*to, parts| to.* = narrow(parts);
            return out;
        }
        const sum = self.sum[first..][0..out.len];
        for (down.weights, 0..) |weight, i| {
            const parts = self.line(down.first + @as(i32, @intCast(i)))[first..][0..out.len];
            const w: Exact = @splat(weight);
            if (i == 0) {
                for (sum, parts) |*to, p| to.* = p * w;
            } else if (i + 1 < down.weights.len) {
                for (sum, parts) |*to, p| to.* += p * w;
            } else for (out, sum, parts) |*to, s, p| {
                to.* = narrow(s + p * w);
            }
        }
        return out;
    }

    /// Row `at` of the picture, as long as the target.
    fn line(self: *Straight, at: i32) []const Exact {
        for (&self.lines) |*kept| if (kept.row == at) return kept.parts;
        const to = &self.lines[self.older];
        self.older ^= 1;
        to.row = at;
        const source = &self.source;
        const long = @as(usize, source.width) * 4;
        const bytes = source.bytes[@as(usize, @intCast(at)) * long ..][0..long];
        if (source.is_opaque or source.is_multiplied) summed(true, &self.across, bytes, to.parts) else summed(false, &self.across, bytes, to.parts);
        return to.parts;
    }

    fn summed(comptime as_it_is: bool, taps: *const Taps, bytes: []const u8, out: []Exact) void {
        const part = struct {
            inline fn part(own: [4]u8) Exact {
                const parts: Exact = @floatFromInt(@as(@Vector(4, u8), own));
                if (as_it_is) return parts;
                const alpha = parts[3] * (1.0 / 255.0);
                return parts * Exact{ alpha, alpha, alpha, 1 };
            }
        }.part;
        if (taps.is_nearest) {
            for (out, taps.first) |*to, x| to.* = part(bytes[@as(usize, @intCast(x)) * 4 ..][0..4].*);
            return;
        }
        var begin: usize = 0;
        for (out, taps.first, taps.starts[1..]) |*to, first, end| {
            const weights = taps.weights[begin..end];
            const own = bytes[@as(usize, @intCast(first)) * 4 ..][0 .. weights.len * 4];
            var sum: Exact = @splat(0);
            for (weights, 0..) |weight, i| sum += part(own[i * 4 ..][0..4].*) * @as(Exact, @splat(weight));
            to.* = sum;
            begin = end;
        }
    }
};

/// Of each pixel along one side: from which one of the picture on it has some in it, and how much of each. Together they are 1.
const Taps = struct {
    first: []i32,
    /// Where in `weights` its own begin; one more than there are pixels.
    starts: []u32 = &.{},
    weights: []f32 = &.{},
    is_nearest: bool = false,
    is_copy: bool = false,

    fn init(scratch: Allocator, part: f64, length: f64, from: f64, to: f64, begin: i32, count: usize, ends: [2]i32, sampling: dl.Sampling) Allocator.Error!Taps {
        const step = if (to == from) 0 else length / (to - from);
        // Where the middle of the first pixel is in the picture.
        const start = part + (@as(f64, @floatFromInt(begin)) + 0.5 - from) * step;
        const first = try scratch.alloc(i32, count);
        const least: f64 = @floatFromInt(ends[0]);
        const most: f64 = @floatFromInt(ends[1]);
        const is_whole = step == 1 and start - 0.5 == @floor(start - 0.5) and start >= least and start + @as(f64, @floatFromInt(count)) <= most + 1.5;
        if (sampling == .nearest or is_whole) {
            for (first, 0..) |*at, i| {
                // (All of it in one go: right between two pixels a sum of rounded steps goes to either.)
                const place = @as(f64, @floatFromInt(begin)) + @as(f64, @floatFromInt(i)) + 0.5 - from;
                at.* = @intFromFloat(std.math.clamp(@floor(part + if (to == from) 0 else place * length / (to - from)), least, most));
            }
            return .{ .first = first, .is_nearest = true, .is_copy = is_whole };
        }
        const starts = try scratch.alloc(u32, count + 1);
        starts[0] = 0;
        const wide = @abs(step);
        if (wide <= 1.0001) {
            // Between two: as much of each as it is near to the middle of the other.
            const weights = try scratch.alloc(f32, 2 * count);
            for (first, 0..) |*at, i| {
                const place = start + @as(f64, @floatFromInt(i)) * step - 0.5;
                const low = @floor(place);
                const weight: f32 = @floatCast(place - low);
                starts[i + 1] = starts[i];
                if (low < least or low >= most) {
                    at.* = @intFromFloat(std.math.clamp(low, least, most));
                    weights[starts[i]] = 1;
                    starts[i + 1] += 1;
                    continue;
                }
                at.* = @intFromFloat(low);
                weights[starts[i]..][0..2].* = .{ 1 - weight, weight };
                starts[i + 1] += 2;
            }
            return .{ .first = first, .starts = starts, .weights = weights };
        }
        // All that it has in it, and of the first and the last as much as is.
        const each: usize = @intFromFloat(@min(@ceil(wide) + 1, most - least + 1));
        const weights = try scratch.alloc(f32, (each + 1) * count);
        for (first, 0..) |*at, i| {
            const middle = start + @as(f64, @floatFromInt(i)) * step;
            const low = std.math.clamp(middle - wide / 2, least, most + 1);
            const high = std.math.clamp(middle + wide / 2, least, most + 1);
            const one = @min(@floor(low), most);
            const last = @max(one, @min(@ceil(high) - 1, most));
            at.* = @intFromFloat(one);
            starts[i + 1] = starts[i];
            var pixel = one;
            while (pixel <= last) : (pixel += 1) {
                // (What is past the edge is as the edge's pixel.)
                const begins = if (pixel == least) middle - wide / 2 else @max(pixel, middle - wide / 2);
                const over = if (pixel == most) middle + wide / 2 else @min(pixel + 1, middle + wide / 2);
                weights[starts[i + 1]] = @floatCast(@max(0, over - begins) / wide);
                starts[i + 1] += 1;
            }
        }
        return .{ .first = first, .starts = starts, .weights = weights };
    }

    const Of = struct { first: i32, weights: []const f32 };

    fn of(self: *const Taps, i: usize) Of {
        if (self.is_nearest) return .{ .first = self.first[i], .weights = &.{1} };
        return .{ .first = self.first[i], .weights = self.weights[self.starts[i]..self.starts[i + 1]] };
    }
};

/// A picture under any matrix.
pub const Aslant = struct {
    source: Source,
    sampling: dl.Sampling,
    /// From the middle of a pixel to the picture's own.
    back: Matrix,
    columns: [2]i32,
    rows: [2]i32,
    /// How many places are looked at in a pixel, across and down each: of one with a depth it is asked at every pixel.
    places: usize,
    /// Whether it begins again past its end, across and down. Else it is past its edge as that is, or nothing (`is_alone`).
    repeats: [2]bool = .{ false, false },
    is_alone: bool = false,

    /// `matrix` puts `target` on the pixels, on which the picture's part is.
    pub fn init(source: Source, target: [4]f64, matrix: *const Matrix, sampling: dl.Sampling) ?Aslant {
        const back = matrix.inverse() orelse return null;
        const across = source.part.width / (target[2] - target[0]);
        const down = source.part.height / (target[3] - target[1]);
        if (!std.math.isFinite(across) or !std.math.isFinite(down)) return null;
        const own = (Matrix{ .m = .{ across, 0, source.part.x - target[0] * across, 0, down, source.part.y - target[1] * down, 0, 0, 1 } }).multiply(&back);
        return .{ .source = source, .sampling = sampling, .back = own, .columns = source.columns(), .rows = source.rows(), .places = placesOf(own.m[0], own.m[1], own.m[3], own.m[4]) };
    }

    /// As many places as leave none of the picture's pixels out.
    fn placesOf(a: f64, b: f64, c: f64, d: f64) usize {
        const wide = @max(std.math.hypot(a, c), std.math.hypot(b, d));
        return if (wide <= 1.0001) 1 else @intFromFloat(@min(16, @ceil(wide * 1.5)));
    }

    pub fn row(self: *const Aslant, y: i32, x: i32, out: pixels.Pixels) void {
        const is_affine = self.back.isAffine();
        for (out, 0..) |*to, i| {
            const middle: P = .{ .x = @as(f64, @floatFromInt(x)) + @as(f64, @floatFromInt(i)) + 0.5, .y = @as(f64, @floatFromInt(y)) + 0.5 };
            var n = self.places;
            if (!is_affine) {
                const here = self.back.apply(middle);
                const right = self.back.apply(.{ .x = middle.x + 1, .y = middle.y });
                const under = self.back.apply(.{ .x = middle.x, .y = middle.y + 1 });
                n = placesOf(right.x - here.x, under.x - here.x, right.y - here.y, under.y - here.y);
            }
            if (self.sampling == .nearest) n = 1;
            if (n == 1) {
                to.* = narrow(self.sample(self.back.apply(middle)));
                continue;
            }
            var sum: Exact = @splat(0);
            const each = 1 / @as(f64, @floatFromInt(n));
            for (0..n) |k| for (0..n) |l| {
                sum += self.sample(self.back.apply(.{ .x = middle.x - 0.5 + (@as(f64, @floatFromInt(l)) + 0.5) * each, .y = middle.y - 0.5 + (@as(f64, @floatFromInt(k)) + 0.5) * each }));
            };
            to.* = narrow(sum * @as(Exact, @splat(@floatCast(each * each))));
        }
    }

    fn sample(self: *const Aslant, p: P) Exact {
        // (A place that is none, or so far away that it is, has the edge.)
        const far = 1 << 30;
        const x = std.math.clamp(if (std.math.isNan(p.x)) 0 else p.x, -far, far);
        const y = std.math.clamp(if (std.math.isNan(p.y)) 0 else p.y, -far, far);
        if (self.sampling == .nearest) return self.pick(@intFromFloat(@floor(x)), @intFromFloat(@floor(y)));
        const left = @floor(x - 0.5);
        const top = @floor(y - 0.5);
        const right: Exact = @splat(@floatCast(x - 0.5 - left));
        const under: Exact = @splat(@floatCast(y - 0.5 - top));
        const i: i32 = @intFromFloat(left);
        const j: i32 = @intFromFloat(top);
        const a = self.pick(i, j);
        const b = self.pick(i + 1, j);
        const c = self.pick(i, j + 1);
        const d = self.pick(i + 1, j + 1);
        const one = a + (b - a) * right;
        const two = c + (d - c) * right;
        return one + (two - one) * under;
    }

    inline fn pick(self: *const Aslant, x: i32, y: i32) Exact {
        const column = self.placed(x, self.columns, self.repeats[0]) orelse return @splat(0);
        const at_row = self.placed(y, self.rows, self.repeats[1]) orelse return @splat(0);
        return self.source.at(column, at_row);
    }

    inline fn placed(self: *const Aslant, at: i32, ends: [2]i32, repeats: bool) ?i32 {
        if (repeats) return ends[0] + @mod(at - ends[0], ends[1] - ends[0] + 1);
        if (self.is_alone and (at < ends[0] or at > ends[1])) return null;
        return std.math.clamp(at, ends[0], ends[1]);
    }
};
