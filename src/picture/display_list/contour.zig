//! The edges of a box whose corners are of another shape than round ones (CSS Borders 4 3.9.4, `corner-shape`), as a path: a list has round rectangles alone.
//!
//! An edge is so far inside of the border box on each side, or outside of it: its corners are not those of a smaller box, but as far from the border box's as a line of that thickness is wide.

const std = @import("std");
const root = @import("root.zig");

const Error = @import("builder.zig").Error;
const V = [2]f64;

const inf = std.math.inf(f64);
const tiny = 1e-6;

/// A corner's curve has no more pieces.
const most_steps = 96;

pub const Contour = struct {
    /// The border box, and its radii as they are used.
    outer: root.RoundRect,
    /// The superellipse parameter of each corner, from the top left one round: 1 is a quarter of an ellipse, 0 a straight line, infinity a right angle; under 0 it is cut out of the box.
    shapes: [4]f64,
    /// How far inside this edge is, from the top one round.
    insets: [4]f64 = @splat(0),

    pub fn within(self: *const Contour, by: [4]f64) Contour {
        var out = self.*;
        for (&out.insets, by) |*inset, more| inset.* += more;
        return out;
    }

    /// 3.9.4.2, "the border contour path", added to the path that is being made: the edge's rectangle without what each corner cuts out of it.
    pub fn addTo(self: *const Contour, to: *root.Builder) Error!void {
        const r = &self.outer.rect;
        const top = r.y + self.insets[0];
        const right = @as(f64, r.x) + r.width - self.insets[1];
        const bottom = @as(f64, r.y) + r.height - self.insets[2];
        const left = r.x + self.insets[3];
        if (right <= left or bottom <= top) return;
        const size: V = .{ r.width, r.height };
        // Each corner from where it begins, with the clock: which way its first side comes from, and which way its second one goes.
        const corners = [4]struct { usize, V, V, V }{
            .{ 1, .{ right, top }, .{ -1, 0 }, .{ 0, 1 } },
            .{ 2, .{ right, bottom }, .{ 0, -1 }, .{ -1, 0 } },
            .{ 3, .{ left, bottom }, .{ 1, 0 }, .{ 0, -1 } },
            .{ 0, .{ left, top }, .{ 0, 1 }, .{ 1, 0 } },
        };
        var pens: [4]Pen = undefined;
        for (corners, &pens) |one, *pen| {
            const which, const corner, const v3, const v2 = one;
            const radius: V = .{ self.outer.radii[which].x, self.outer.radii[which].y };
            const across = self.insets[if (which == 0 or which == 3) 3 else 1];
            const down = self.insets[if (which < 2) 0 else 2];
            // "adjustedInset": what the radius is less there than it was, for an edge outside of the border's with a corner that is hardly round.
            const adjusted: V = .{ radius[0] - grown(radius, 0, size, -across), radius[1] - grown(radius, 1, size, -down) };
            const start: usize = if (v3[0] == 0) 0 else 1;
            pen.* = .{};
            pen.corner(radius[start], radius[start ^ 1], adjusted[start], adjusted[start ^ 1], corner, v3, v2, self.shapes[which]);
            pen.keepInside(corner, v3, v2);
            pen.keepBefore(corner, v3, v2, .{ right - left, bottom - top });
        }
        // (Two corners that meet are cut where they do.)
        for (0..4) |i| pens[i].join(&pens[(i + 1) % 4]);
        var is_open = false;
        for (&pens) |*pen| for (pen.points[pen.first..pen.count]) |p| {
            const x: f32 = @floatCast(p[0]);
            const y: f32 = @floatCast(p[1]);
            if (is_open) try to.lineTo(x, y) else try to.moveTo(x, y);
            is_open = true;
        };
        if (is_open) try to.close();
    }
};

/// 3.3.1, "outset-adjusted border radius".
fn grown(radius: V, axis: usize, size: V, outset: f64) f64 {
    const own = radius[axis];
    if (outset <= 0) return own + outset;
    const coverage = 2 * @min(radius[0] / size[0], radius[1] / size[1]);
    if (own > outset or coverage > 1) return own + outset;
    const rest = 1 - own / outset;
    return own + outset * (1 - rest * rest * rest * (1 - coverage * coverage * coverage));
}

/// 3.9.6, "the normalized superellipse half corner".
pub fn halfCorner(k: f64) f64 {
    if (k == -inf) return 0;
    if (k == inf) return 1;
    const convex = std.math.pow(f64, 0.5, 1 / std.math.pow(f64, 2, @abs(k)));
    return if (k < 0) 1 - convex else convex;
}

/// The edge of one corner, from the side before it to the one behind it.
const Pen = struct {
    points: [most_steps + 12]V = undefined,
    first: usize = 0,
    count: usize = 0,

    fn line(self: *Pen, p: V) void {
        if (self.count != 0 and self.points[self.count - 1][0] == p[0] and self.points[self.count - 1][1] == p[1]) return;
        self.points[self.count] = p;
        self.count += 1;
    }

    /// Leaves of it what is within the two sides that meet in `corner`: from where it comes in over the first one to where it goes out over the second.
    fn keepInside(self: *Pen, corner_: V, v3: V, v2: V) void {
        const points = self.points[0..self.count];
        // How far from the first side each is, to the inside, and how far from the second.
        const deep = struct {
            fn deep(p: V, from: V, way: V) f64 {
                return (p[0] - from[0]) * way[0] + (p[1] - from[1]) * way[1];
            }
        }.deep;
        var begin: usize = 0;
        for (points, 0..) |p, i| if (deep(p, corner_, v2) < -tiny) {
            begin = i + 1;
        };
        if (begin >= points.len) return self.only(corner_);
        if (begin != 0) {
            begin -= 1;
            const a = points[begin];
            const b = points[begin + 1];
            const from = deep(a, corner_, v2);
            const to = deep(b, corner_, v2);
            points[begin] = plus(a, .{ b[0] - a[0], b[1] - a[1] }, -from / (to - from));
        }
        var end = points.len;
        for (points[begin..], begin..) |p, i| if (deep(p, corner_, v3) < -tiny) {
            end = i;
            break;
        };
        if (end == begin) return self.only(corner_);
        if (end != points.len) {
            const a = points[end - 1];
            const b = points[end];
            const from = deep(a, corner_, v3);
            const to = deep(b, corner_, v3);
            points[end] = plus(a, .{ b[0] - a[0], b[1] - a[1] }, from / (from - to));
            end += 1;
        }
        self.first = begin;
        self.count = end;
    }

    /// ... and of one that is larger than this edge is what is before the two sides across from those: it comes in over the one, and goes out over the other.
    fn keepBefore(self: *Pen, corner_: V, v3: V, v2: V, size: V) void {
        const points = self.points[0..self.count];
        const long3 = @abs(v3[0]) * size[0] + @abs(v3[1]) * size[1];
        const long2 = @abs(v2[0]) * size[0] + @abs(v2[1]) * size[1];
        const beyond = struct {
            fn beyond(p: V, from: V, way: V, long: f64) f64 {
                return (p[0] - from[0]) * way[0] + (p[1] - from[1]) * way[1] - long;
            }
        }.beyond;
        while (self.first + 1 < self.count and beyond(points[self.first], corner_, v3, long3) > tiny) {
            const a = points[self.first];
            const b = points[self.first + 1];
            const from = beyond(a, corner_, v3, long3);
            const to = beyond(b, corner_, v3, long3);
            if (to < 0) {
                points[self.first] = plus(a, .{ b[0] - a[0], b[1] - a[1] }, from / (from - to));
                break;
            }
            self.first += 1;
        }
        while (self.first + 1 < self.count and beyond(points[self.count - 1], corner_, v2, long2) > tiny) {
            const a = points[self.count - 1];
            const b = points[self.count - 2];
            const from = beyond(a, corner_, v2, long2);
            const to = beyond(b, corner_, v2, long2);
            if (to < 0) {
                points[self.count - 1] = plus(a, .{ b[0] - a[0], b[1] - a[1] }, from / (from - to));
                break;
            }
            self.count -= 1;
        }
    }

    fn only(self: *Pen, p: V) void {
        self.points[0] = p;
        self.first = 0;
        self.count = 1;
    }

    /// Where the edges of two corners beside one another cross, the one ends and the other begins.
    fn join(self: *Pen, next: *Pen) void {
        const a = self.points[self.first..self.count];
        const b = next.points[next.first..next.count];
        if (a.len < 2 or b.len < 2) return;
        for (0..a.len - 1) |i| for (0..b.len - 1) |k| {
            const j = b.len - 2 - k;
            const at = segments(a[i], a[i + 1], b[j], b[j + 1]) orelse continue;
            self.points[self.first + i + 1] = at;
            self.count = self.first + i + 2;
            next.first += j;
            next.points[next.first] = at;
            return;
        };
    }

    /// "The border-aligned corner clip-out path": what is outside of the corner, of which the edge goes along the inner side. The names are the text's.
    fn corner(self: *Pen, start_radius: f64, end_radius: f64, start_inset: f64, end_inset: f64, target: V, v3: V, v2: V, k: f64) void {
        if (start_radius <= 0 or end_radius <= 0 or k == inf) return self.line(target);
        const original = plus(plus(target, v3, -end_inset), v2, -start_inset);
        const original_start = plus(original, v3, end_radius);
        const original_end = plus(original, v2, start_radius);
        const control = std.math.clamp(halfCorner(k) / (@sqrt(2.0) - 1.0) - 1.0 / @sqrt(2.0), 0, 1);
        const difference = std.math.clamp(end_inset - start_inset, -start_radius, end_radius);
        if (k <= 0 and (difference == -start_radius or difference == end_radius)) return self.line(target);
        var start_control = control;
        var end_control = control;
        if (difference != 0) {
            const long = @sqrt(@max(0, start_radius * start_radius + end_radius * end_radius - difference * difference));
            const x = end_radius * difference + start_radius * long;
            const y = -start_radius * difference + end_radius * long;
            const bevel = (start_radius * y) / (start_radius * y + end_radius * x);
            start_control = if (k < 0) bevel * (2 * control) else 1 - (1 - bevel) * (2 * (1 - control));
            end_control = 2 * control - start_control;
        }
        const start_normal = turned(normal(.{ (1 - start_control) * start_radius, start_control * end_radius }), v3, v2);
        const end_normal = turned(normal(.{ end_control * start_radius, (1 - end_control) * end_radius }), v3, v2);
        var start = plus(original_start, start_normal, start_inset);
        var end = plus(original_end, end_normal, end_inset);
        const start_tangent: V = .{ start_normal[1], -start_normal[0] };
        const end_tangent: V = .{ -end_normal[1], end_normal[0] };
        var miter_start = start;
        var miter_end = end;
        if (start_inset < 0) {
            miter_start = crossing(start, start_tangent, target, v3) orelse start;
            if (k >= 0) start = miter_start;
        }
        if (end_inset < 0) {
            miter_end = crossing(end, end_tangent, target, v2) orelse end;
            if (k >= 0) end = miter_end;
        }
        const high = dot(.{ end[0] - start[0], end[1] - start[1] }, v2);
        const outer = plus(end, v2, -high);
        const center = plus(start, v2, high);
        var own: ?V = null;
        if (k < 0 and start_inset < 0 and end_inset < 0) {
            if (-end_inset >= start_radius) own = onSegment(miter_start, start, miter_end, end);
            if (-start_inset >= end_radius and own == null) own = onSegment(miter_end, end, miter_start, start);
        }
        self.line(miter_start);
        if (own) |at| {
            self.line(at);
        } else if (k == -inf) {
            self.line(start);
            self.line(center);
            self.line(end);
        } else if (k > 0 or k <= -1) {
            self.line(start);
            const n = std.math.pow(f64, 2, @abs(k));
            const middle = if (k < 0) outer else center;
            const steps = stepsOf(start, end);
            for (1..steps) |i| {
                // (By the angle, so that no two of them are far from one another where it turns.)
                const angle = std.math.pi / 2.0 * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
                self.line(mapped(std.math.pow(f64, @sin(angle), 2 / n), std.math.pow(f64, @cos(angle), 2 / n), start, end, middle));
            }
            self.line(end);
        } else {
            self.line(start);
            if (k < 0) {
                const middle = crossing(start, start_tangent, end, end_tangent) orelse start;
                const steps = stepsOf(start, end);
                for (1..steps) |i| {
                    const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(steps));
                    self.line(mapped(1 - @sqrt(1 - t), 1 - @sqrt(t), start, end, middle));
                }
            }
            self.line(end);
        }
        self.line(miter_end);
    }
};

fn stepsOf(a: V, b: V) usize {
    return @intFromFloat(std.math.clamp(@ceil(@sqrt(std.math.hypot(b[0] - a[0], b[1] - a[1])) * 3), 8, most_steps));
}

/// "mapPointToCorner".
fn mapped(x: f64, y: f64, start: V, end: V, center: V) V {
    return .{ center[0] + (end[0] - center[0]) * x + (start[0] - center[0]) * y, center[1] + (end[1] - center[1]) * x + (start[1] - center[1]) * y };
}

fn plus(p: V, v: V, by: f64) V {
    return .{ p[0] + v[0] * by, p[1] + v[1] * by };
}

fn dot(a: V, b: V) f64 {
    return a[0] * b[0] + a[1] * b[1];
}

fn normal(v: V) V {
    const long = std.math.hypot(v[0], v[1]);
    return if (long == 0) v else .{ v[0] / long, v[1] / long };
}

fn turned(v: V, v3: V, v2: V) V {
    return .{ v3[0] * v[0] + v2[0] * v[1], v3[1] * v[0] + v2[1] * v[1] };
}

/// Where the line through `p` along `u` meets that through `q` along `v`; null for two that never do.
fn crossing(p: V, u: V, q: V, v: V) ?V {
    const d = u[0] * v[1] - u[1] * v[0];
    if (@abs(d) < 1e-9) return null;
    const t = ((q[0] - p[0]) * v[1] - (q[1] - p[1]) * v[0]) / d;
    return plus(p, u, t);
}

/// Where the piece from `a` to `b` meets that from `c` to `d`.
fn segments(a: V, b: V, c: V, d: V) ?V {
    const at = onSegment(a, b, c, d) orelse return null;
    const u: V = .{ d[0] - c[0], d[1] - c[1] };
    const long = dot(u, u);
    if (long == 0) return null;
    const t = dot(.{ at[0] - c[0], at[1] - c[1] }, u) / long;
    return if (t >= 0 and t <= 1) at else null;
}

/// Where the piece from `a` to `b` meets the line through `c` and `d`.
fn onSegment(a: V, b: V, c: V, d: V) ?V {
    const u: V = .{ b[0] - a[0], b[1] - a[1] };
    const at = crossing(a, u, c, .{ d[0] - c[0], d[1] - c[1] }) orelse return null;
    const long = dot(u, u);
    if (long == 0) return null;
    const t = dot(.{ at[0] - a[0], at[1] - a[1] }, u) / long;
    return if (t >= 0 and t <= 1) at else null;
}

test "the edge of a box with corners cut off, and one inside of it that is as far from that everywhere" {
    var b: root.Builder = .init(std.testing.allocator);
    defer b.deinit();
    const own: Contour = .{ .outer = .{ .rect = .of(0, 0, 100, 100), .radii = @splat(.{ .x = 20, .y = 20 }) }, .shapes = @splat(0) };
    try b.beginPath();
    try own.addTo(&b);
    _ = try b.endPath();
    try b.beginPath();
    try own.within(@splat(10)).addTo(&b);
    _ = try b.endPath();
    var list = try b.finish(.{ .x = 100, .y = 100 });
    defer list.deinit();
    const points = list.list.tables.points;
    // Of the top right corner: 20 from the corner on both sides, and 10 inside of that line, which is 10 / sin 45 degrees along the sides.
    try std.testing.expectApproxEqAbs(@as(f32, 80), points[0].x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0), points[0].y, 0.01);
    const inner = root.some(list.list.tables.points, .{ .start = list.list.tables.paths[1].points.start, .len = list.list.tables.paths[1].points.len });
    for (inner) |p| {
        // No point of it is nearer to the cut corner than 10.
        try std.testing.expect((100 - @as(f64, p.x) + p.y - 20) / @sqrt(2.0) >= 10 - 0.01);
    }
}
