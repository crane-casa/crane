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
    // (3.9.5 has them smaller still where two corners that are cut into the box, a scoop or a notch, would meet across it. Here each is cut out by itself.)
    var least: f64 = 1;
    for ([4]f64{ width, height, width, height }, 0..) |length, i| {
        const both = out.radii[i][i % 2] + out.radii[(i + 1) % 4][i % 2];
        if (both > length) least = @min(least, length / both);
    }
    if (least < 1) for (&out.radii) |*radius| {
        for (radius) |*axis| axis.* *= least;
    };
    return out;
}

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
