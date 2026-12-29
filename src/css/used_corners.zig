//! The corners of a box as they are used (CSS Borders 4 3): its `border-radius` in px, with the percentages of the box, and all of them made smaller
//! where two have no room beside one another; and `corner-shape`. How large the box is, is the reader's to know.

const std = @import("std");
const Allocator = std.mem.Allocator;
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const ComputedStyle = @import("computed_style.zig").ComputedStyle;

const Longhand = properties.Longhand;

/// Each list begins at the top left corner and goes round.
pub const Corners = struct {
    /// How far a corner's curve goes along the top or the bottom of the box, and along its side.
    radii: [4][2]f64,
    /// The superellipse parameter of the curve (3.7): 1 is a quarter of an ellipse, 0 a straight line, infinity a right angle.
    shapes: [4]f64,
};

const radii = [4]Longhand{ .border_top_left_radius, .border_top_right_radius, .border_bottom_right_radius, .border_bottom_left_radius };
const shapes = [4]Longhand{ .corner_top_left_shape, .corner_top_right_shape, .corner_bottom_right_shape, .corner_bottom_left_shape };

/// More than any box is long: `calc(infinity * 1px)`, which pages write for a pill, is as good.
const farthest = 1e9;

/// The corners of a box of `style` whose border box is `width` by `height`; null where none is round, as in most.
///
/// Those of a table and its cells whose borders are collapsed too, which "have no effect" by 3.4, and are round in Chrome and Firefox (docs/deviations.md).
pub fn of(allocator: Allocator, style: *const ComputedStyle, width: f64, height: f64) Allocator.Error!?Corners {
    var out: Corners = .{ .radii = @splat(.{ 0, 0 }), .shapes = @splat(1) };
    var any = false;
    inline for (radii, &out.radii) |longhand, *radius| {
        const value = style.get(longhand);
        if (value == .corner_radius and value.corner_radius != .zero) {
            for (value.corner_radius.axes(), [2]f64{ width, height }, radius) |axis, size, *used| used.* = std.math.clamp(try lengthOf(allocator, axis, size), 0, farthest);
            // 3.5: "If either length is zero, the corner is square, not rounded."
            if (radius[0] > 0 and radius[1] > 0) any = true else radius.* = .{ 0, 0 };
        }
    }
    if (!any) return null;
    inline for (shapes, &out.shapes) |longhand, *shape| {
        const value = style.get(longhand);
        if (value == .number) shape.* = value.number;
    }
    // 3.3: "Let f = min(1, Li / Si), where i is top, right, bottom, left, Si is the sum of the two corresponding radii of the corners on side i (...).
    // If f < 1, then all corner radii are reduced by multiplying them by f."
    //
    var least: f64 = @min(1, oppositeScale(&out, width, height));
    for ([4]f64{ width, height, width, height }, 0..) |length, i| {
        const both = out.radii[i][i % 2] + out.radii[(i + 1) % 4][i % 2];
        if (both > length) least = @min(least, length / both);
    }
    if (least < 1) for (&out.radii) |*radius| {
        for (radius) |*axis| axis.* *= least;
    };
    return out;
}

/// 3.9.5, "the opposite corner scale factor": how much smaller two corners across the box from one another have to be not to meet, where one of them is cut into the box, a scoop or a notch.
fn oppositeScale(corners: *const Corners, width: f64, height: f64) f64 {
    const hollow = for (corners.shapes) |shape| {
        if (shape < 0) break true;
    } else false;
    if (!hollow) return 1;
    var least: f64 = 1;
    for (0..2) |i| {
        const one = Hull.of(corners, i, width, height);
        const other = Hull.of(corners, i + 2, width, height);
        if (one.count == 0 or other.count == 0 or !one.meets(&other, 1)) continue;
        var low: f64 = 0;
        var high: f64 = 1;
        for (0..30) |_| {
            const middle = (low + high) / 2;
            if (one.meets(&other, middle)) high = middle else low = middle;
        }
        least = @min(least, low);
    }
    return least;
}

/// "The normalized inner corner hull" of a corner, on its box: a polygon around what the corner takes of it, whose first point is the corner itself.
const Hull = struct {
    points: [5][2]f64 = undefined,
    count: usize = 0,

    fn of(corners: *const Corners, which: usize, width: f64, height: f64) Hull {
        const radius = corners.radii[which];
        var out: Hull = .{};
        if (radius[0] <= 0 or radius[1] <= 0 or corners.shapes[which] == std.math.inf(f64)) return out;
        const add = struct {
            fn add(self: *Hull, x: f64, y: f64) void {
                self.points[self.count] = .{ x, y };
                self.count += 1;
            }
        }.add;
        // (From the middle of the corner, 0, to its two sides, 1.)
        add(&out, 1, 1);
        add(&out, 1, 0);
        const k = corners.shapes[which];
        if (k < 0) {
            // The line across the diagonal at the middle of the curve.
            const half = if (k == -std.math.inf(f64)) 0 else 1 - std.math.pow(f64, 0.5, 1 / std.math.pow(f64, 2, -k));
            add(&out, 2 * half, 0);
            add(&out, 0, 2 * half);
        }
        add(&out, 0, 1);
        const is_right = which == 1 or which == 2;
        const is_low = which == 2 or which == 3;
        for (out.points[0..out.count]) |*p| {
            const x = radius[0] * (1 - p[0]);
            const y = radius[1] * (1 - p[1]);
            p.* = .{ if (is_right) width - x else x, if (is_low) height - y else y };
        }
        return out;
    }

    fn scaled(self: *const Hull, by: f64) Hull {
        var out = self.*;
        for (out.points[1..self.count]) |*p| for (p, self.points[0]) |*n, origin| {
            n.* = origin + (n.* - origin) * by;
        };
        return out;
    }

    /// Whether the two have anything in common, both made so much smaller: no line of a side of either parts them.
    fn meets(self: *const Hull, other: *const Hull, by: f64) bool {
        const a = self.scaled(by);
        const b = other.scaled(by);
        for ([_]*const Hull{ &a, &b }) |hull| for (0..hull.count) |i| {
            const p = hull.points[i];
            const q = hull.points[(i + 1) % hull.count];
            const across: [2]f64 = .{ q[1] - p[1], p[0] - q[0] };
            if (across[0] == 0 and across[1] == 0) continue;
            const one = a.along(across);
            const two = b.along(across);
            const tiny = 1e-6 * std.math.hypot(across[0], across[1]);
            if (one[1] <= two[0] + tiny or two[1] <= one[0] + tiny) return false;
        };
        return true;
    }

    fn along(self: *const Hull, way: [2]f64) [2]f64 {
        var out = [2]f64{ std.math.inf(f64), -std.math.inf(f64) };
        for (self.points[0..self.count]) |p| {
            const at = p[0] * way[0] + p[1] * way[1];
            out = .{ @min(out[0], at), @max(out[1], at) };
        }
        return out;
    }
};

/// A computed length or percentage, of `size`.
fn lengthOf(allocator: Allocator, value: values.Value, size: f64) Allocator.Error!f64 {
    switch (value) {
        .length => |length| return if (length.unit == .percent) length.value * size / 100 else length.value,
        .calculation => |expression| {
            const computed = try expression.compute(allocator, .{ .percentage_basis = size });
            defer computed.unref();
            const number = computed.computedNumber() orelse return 0;
            return if (std.math.isNan(number.value)) 0 else number.value;
        },
        else => return 0,
    }
}
