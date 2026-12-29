//! The colours of a gradient, a row of pixels at a time.

const std = @import("std");
const hot = @import("invariant").hot;
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const Allocator = std.mem.Allocator;
const Exact = pixels.Exact;
const Pixel = pixels.Pixel;
const Matrix = geometry.Matrix;
const P = geometry.P;

pub const Gradient = struct {
    kind: dl.GradientKind,
    spread: dl.Spread,
    /// Colours that are multiplied with their alpha already, or are after they are mixed.
    is_multiplied: bool,
    /// From one stop to the next, in order, and what is before the first and after the last.
    parts: []const Part,
    first: Exact,
    last: Exact,
    begins: f64,
    ends: f64,
    /// From a pixel to the gradient's own space, whose zero is at `from`.
    back: Matrix,
    /// Of `to`, seen from there.
    dx: f64,
    dy: f64,
    from_radius: f64,
    more_radius: f64,
    angle: f64,
    alpha: f32,

    /// The middle of a pixel may lie right on a stop, and then it is behind that: at the middle of 25 px, or on the last one of a gradient that ends there. By its last digits it would be on either side, as they
    /// are where the gradient is in the picture. So an offset is so much more than it comes to.
    const hair = 1e-11;
    /// Where one ends that is nothing beyond its last stop.
    const last_seen = 1 + 2 * hair;

    /// The colour at t is `color + (t - from) * rate`.
    const Part = struct { from: f64, to: f64, color: Exact, rate: Exact };

    /// The one that `matrix` puts on the pixels, with all of it `alpha` as much there. Null: there is nothing to be seen of it. The parts are `scratch`'s.
    pub fn init(scratch: Allocator, of: *const dl.Gradient, stops: []const dl.Stop, matrix: *const Matrix, alpha: f32) Allocator.Error!?Gradient {
        const own = matrix.multiply(&.of(of.matrix));
        const back = own.inverse() orelse return null;
        const is_multiplied = of.premultiplied == .yes;
        const parts = try scratch.alloc(Part, stops.len - 1);
        var n: usize = 0;
        for (stops[0 .. stops.len - 1], stops[1..]) |*a, *b| {
            if (!(b.offset > a.offset)) continue;
            const color = colorOf(a.color, is_multiplied);
            parts[n] = .{ .from = a.offset, .to = b.offset, .color = color, .rate = (colorOf(b.color, is_multiplied) - color) / @as(Exact, @splat(b.offset - a.offset)) };
            n += 1;
        }
        const from: P = .of(of.from);
        return .{
            .kind = of.kind,
            .spread = of.spread,
            .is_multiplied = is_multiplied,
            .parts = parts[0..n],
            .first = pixels.multiplied(stops[0].color),
            .last = pixels.multiplied(stops[stops.len - 1].color),
            .begins = stops[0].offset,
            .ends = stops[stops.len - 1].offset,
            .back = (Matrix{ .m = .{ 1, 0, -from.x, 0, 1, -from.y, 0, 0, 1 } }).multiply(&back),
            .dx = @as(f64, of.to.x) - of.from.x,
            .dy = @as(f64, of.to.y) - of.from.y,
            .from_radius = of.from_radius,
            .more_radius = @as(f64, of.to_radius) - of.from_radius,
            .angle = of.angle,
            .alpha = std.math.clamp(alpha, 0, 1),
        };
    }

    fn colorOf(color: dl.Color, is_multiplied: bool) Exact {
        return if (is_multiplied) pixels.multiplied(color) else .{ color.red, color.green, color.blue, color.alpha };
    }

    /// The pixels from `x` on in the row `y`.
    pub fn row(self: *const Gradient, y: i32, x: i32, out: pixels.Pixels) void {
        const from: P = .{ .x = @as(f64, @floatFromInt(x)) + 0.5, .y = @as(f64, @floatFromInt(y)) + 0.5 };
        if (self.kind == .linear and self.back.isAffine()) {
            const long = self.dx * self.dx + self.dy * self.dy;
            // (One of no length is all its last colour.)
            if (long == 0) return self.level(1, out);
            const p = self.back.apply(from);
            const t = (p.x * self.dx + p.y * self.dy) / long;
            return self.along(t + hair, (self.back.m[0] * self.dx + self.back.m[3] * self.dy) / long, out);
        }
        // One pixel is mostly between the same two stops as the one before it.
        var near: Place = .{ .t = 0, .from = 1, .to = 0, .part = null };
        const is_plain = self.spread == .pad or self.spread == .none;
        // Around one point the offset is how far away it is, and nothing else.
        const is_round = self.kind == .radial and self.dx == 0 and self.dy == 0 and self.more_radius != 0 and self.back.isAffine();
        const start = self.back.apply(from);
        const all: Exact = @splat(self.alpha * 255);
        var i: usize = 0;
        while (i < out.len) : (i += 1) {
            if (is_round and is_plain and self.is_multiplied) while (i + 4 <= out.len) : (i += 4) {
                out[i..][0..4].* = self.fourAround(start, i, near, all) orelse break;
            };
            if (i == out.len) return;
            const to = &out[i];
            const more: f64 = @floatFromInt(i);
            const t = if (is_round) blk: {
                const px = start.x + more * self.back.m[0];
                const py = start.y + more * self.back.m[3];
                break :blk (@sqrt(px * px + py * py) - self.from_radius) / self.more_radius + hair;
            } else hair + (self.offsetAt(self.back.apply(.{ .x = from.x + more, .y = from.y })) orelse {
                to.* = 0;
                continue;
            });
            if (is_plain and t >= near.from and t < near.to) if (near.part) |part| if (self.is_multiplied) {
                to.* = pixels.narrowed((part.color + part.rate * @as(Exact, @splat(@floatCast(t - part.from)))) * all);
                continue;
            };
            near = self.placeOf(t) orelse {
                to.* = 0;
                continue;
            };
            to.* = self.colorOn(&near);
        }
    }

    /// Four pixels at once, from the `i`th after `start` on, where all of them are between the two stops of `near`. Null: they are not.
    fn fourAround(self: *const Gradient, start: P, i: usize, near: Place, all: Exact) callconv(hot) ?[4]Pixel {
        const part = near.part orelse return null;
        const steps = Exact{ 0, 1, 2, 3 } + @as(Exact, @splat(@floatFromInt(i)));
        const x = @as(Exact, @splat(@floatCast(start.x))) + steps * @as(Exact, @splat(@floatCast(self.back.m[0])));
        const y = @as(Exact, @splat(@floatCast(start.y))) + steps * @as(Exact, @splat(@floatCast(self.back.m[3])));
        const t = (@sqrt(x * x + y * y) - @as(Exact, @splat(@floatCast(self.from_radius)))) * @as(Exact, @splat(@floatCast(1 / self.more_radius)));
        // (By a little more than a rounding: at the stop itself it is asked exactly.)
        const close = 1e-5;
        if (!(@reduce(.Min, t) >= near.from + close and @reduce(.Max, t) < near.to - close)) return null;
        const after = t - @as(Exact, @splat(@floatCast(part.from)));
        var out: [4]Pixel = undefined;
        inline for (0..4) |k| out[k] = pixels.narrowed((part.color + part.rate * @as(Exact, @splat(after[k]))) * all);
        return out;
    }

    fn level(self: *const Gradient, t: f64, out: pixels.Pixels) void {
        pixels.set(out, self.colorAt(t));
    }

    /// A row in which the offset goes on by `step` from each pixel to the next.
    fn along(self: *const Gradient, start: f64, step: f64, out: pixels.Pixels) void {
        if (@abs(step) * @as(f64, @floatFromInt(out.len)) < 1e-7) return self.level(start, out);
        var i: usize = 0;
        while (i < out.len) {
            const t = start + step * @as(f64, @floatFromInt(i));
            const at = self.placeOf(t) orelse {
                // Before it or after it, where there is nothing: until it begins, or to the end.
                const until: f64 = if (step > 0 and t < 0) -t / step else if (step < 0 and t > 1) (last_seen - t) / step else std.math.inf(f64);
                const n = countOf(until, out.len - i);
                @memset(out[i..][0..n], 0);
                i += n;
                continue;
            };
            const speed = if (at.is_back) -step else step;
            const n = countOf(if (speed > 0) (at.to - at.t) / speed else (at.t - at.from) / -speed + 1e-9, out.len - i);
            const part = at.part orelse {
                pixels.set(out[i..][0..n], self.done(if (at.is_after) self.last else self.first, true));
                i += n;
                continue;
            };
            const begin = part.color + part.rate * @as(Exact, @splat(@floatCast(at.t - part.from)));
            const each = part.rate * @as(Exact, @splat(@floatCast(speed)));
            var k: Exact = @splat(0);
            if (self.is_multiplied) {
                // (Between two colours nothing goes over: no part of it is less than 0 or more than all.)
                const all: Exact = @splat(self.alpha * 255);
                for (out[i..][0..n]) |*to| {
                    to.* = pixels.narrowed(begin * all + each * all * k);
                    k += @splat(1);
                }
            } else for (out[i..][0..n]) |*to| {
                to.* = self.done(begin + each * k, false);
                k += @splat(1);
            }
            i += n;
        }
    }

    /// How many pixels are no farther than `until`: one at least.
    fn countOf(until: f64, most: usize) usize {
        const n = @ceil(until);
        return if (n >= @as(f64, @floatFromInt(most))) most else @max(1, @as(usize, @intFromFloat(@max(n, 0))));
    }

    const Place = struct {
        /// Where in 0 to 1, or beside it.
        t: f64,
        /// The same is true from here to before there.
        from: f64,
        to: f64,
        /// Null: before the first stop, or after the last.
        part: ?*const Part,
        is_after: bool = false,
        /// Whether it goes the other way round there.
        is_back: bool = false,
    };

    /// Where `at` comes to lie. Null: where nothing is.
    fn placeOf(self: *const Gradient, at: f64) ?Place {
        var t = at;
        var is_back = false;
        switch (self.spread) {
            .repeat => t -= @floor(t),
            .reflect => {
                t -= 2 * @floor(t / 2);
                if (t > 1) {
                    t = 2 - t;
                    is_back = true;
                }
            },
            .none => if (t < 0 or t > last_seen) return null,
            else => {},
        }
        // (A period ends at 1, whatever is after the last stop.)
        const is_cut = self.spread == .repeat or self.spread == .reflect;
        const least: f64 = if (is_cut or self.spread == .none) 0 else -std.math.inf(f64);
        const most: f64 = if (is_cut or self.spread == .none) 1 else std.math.inf(f64);
        for (self.parts) |*part| {
            if (t >= part.to) continue;
            if (t < part.from) break;
            return .{ .t = t, .from = part.from, .to = part.to, .part = part, .is_back = is_back };
        }
        if (t < self.begins) return .{ .t = t, .from = least, .to = self.begins, .part = null, .is_back = is_back };
        return .{ .t = t, .from = self.ends, .to = if (self.spread == .none) 1 + 1e-9 else most, .part = null, .is_after = true, .is_back = is_back };
    }

    fn colorAt(self: *const Gradient, at: f64) Pixel {
        return self.colorOn(&(self.placeOf(at) orelse return 0));
    }

    fn colorOn(self: *const Gradient, place: *const Place) Pixel {
        const part = place.part orelse return self.done(if (place.is_after) self.last else self.first, true);
        return self.done(part.color + part.rate * @as(Exact, @splat(@floatCast(place.t - part.from))), self.is_multiplied);
    }

    fn done(self: *const Gradient, color: Exact, is_multiplied: bool) callconv(hot) Pixel {
        var out = color;
        if (!is_multiplied) {
            const cut = @min(@max(color, @as(Exact, @splat(0))), @as(Exact, @splat(1)));
            out = cut * Exact{ cut[3], cut[3], cut[3], 1 };
        }
        return pixels.rounded(out * @as(Exact, @splat(self.alpha)));
    }

    /// The offset of a place in the gradient's own space. Null: no circle of it goes there.
    fn offsetAt(self: *const Gradient, p: P) ?f64 {
        switch (self.kind) {
            .linear => {
                const long = self.dx * self.dx + self.dy * self.dy;
                return if (long == 0) 1 else (p.x * self.dx + p.y * self.dy) / long;
            },
            .conic => {
                const turn = (std.math.atan2(p.y, p.x) - self.angle) / (2 * std.math.pi);
                return turn - @floor(turn);
            },
            .radial => {
                // The largest t whose circle goes through p, and has a radius: |p - c(t)| = r(t).
                const r0 = self.from_radius;
                const dr = self.more_radius;
                const a = self.dx * self.dx + self.dy * self.dy - dr * dr;
                const b = p.x * self.dx + p.y * self.dy + r0 * dr;
                const c = p.x * p.x + p.y * p.y - r0 * r0;
                if (@abs(a) < 1e-12) {
                    if (b == 0) return null;
                    const t = c / (2 * b);
                    return if (r0 + t * dr < 0) null else t;
                }
                const d = b * b - a * c;
                if (d < 0) return null;
                const root = @sqrt(d);
                const one = (b + root) / a;
                const other = (b - root) / a;
                if (r0 + @max(one, other) * dr >= 0) return @max(one, other);
                return if (r0 + @min(one, other) * dr >= 0) @min(one, other) else null;
            },
            _ => return null,
        }
    }
};
