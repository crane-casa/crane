//! The matrix that an element's coordinates are transformed by (CSS Transforms 2 3.1, "current transformation matrix"): its `translate`,
//! `rotate`, `scale` and `transform`, in this order, around its `transform-origin`, with the percentages of its reference box. What a box
//! is on is the reader's to know: an SVG element has it from its drawing (dom.svg_geometry), a CSS box from the layout.

const std = @import("std");
const Allocator = std.mem.Allocator;
const box_transforms = @import("box_transform_values.zig");
const functions = @import("transform_functions.zig");
const transform_values = @import("transform_values.zig");
const ComputedStyle = @import("computed_style.zig").ComputedStyle;

/// Column-major: the element in column c, row r is at c * 4 + r.
pub const Matrix = box_transforms.Matrix;

/// The reference box of an element, from where its coordinates begin.
pub const Reference = struct { x: f64 = 0, y: f64 = 0, width: f64 = 0, height: f64 = 0 };

/// Where `offset-path` has an element (dom.motion_path), in the coordinates of its reference box: its anchor comes to `to`, and it is turned about it, in degrees.
pub const Offset = struct { to: [2]f64, turn: f64, anchor: [2]f64 };

/// Whether `style` transforms its element at all: of nearly every one it does not.
pub fn transforms(style: *const ComputedStyle) bool {
    return !(style.get(.transform).isKeyword(.none) and style.get(.translate).isKeyword(.none) and
        style.get(.rotate).isKeyword(.none) and style.get(.scale).isKeyword(.none) and style.get(.offset_path).isKeyword(.none));
}

/// The matrix of `style`, or null where `transforms` is false. `offset`: what `offset-path` does, which who asks has found.
pub fn matrixOf(allocator: Allocator, style: *const ComputedStyle, box: Reference, offset: ?Offset) Allocator.Error!?Matrix {
    if (!transforms(style)) return null;
    const size: [2]f64 = .{ box.width, box.height };
    const origin = try origin3(allocator, style, size);
    // "Start with the identity matrix. Translate by the computed X, Y, and Z values of transform-origin. Translate by the computed X, Y,
    // and Z values of translate. Rotate by the computed <angle> about the specified axis of rotate. Scale by the computed X, Y, and Z
    // values of scale. (...) Multiply by each of the transform functions in transform from left to right. Translate by the negated
    // computed X, Y and Z values of transform-origin."
    var matrix = translation(box.x + origin[0], box.y + origin[1], origin[2]);
    inline for (.{ .translate, .rotate, .scale }) |longhand| {
        const value = style.get(longhand);
        if (value == .transform) if (try individual(allocator, value.transform, size)) |own| {
            matrix = box_transforms.multiply(matrix, own);
        };
    }
    // "Translate and rotate by the transform specified by offset."
    if (offset) |own| {
        const x = box.x + origin[0];
        const y = box.y + origin[1];
        matrix = box_transforms.multiply(matrix, translation(own.to[0] - x, own.to[1] - y, 0));
        if (own.turn != 0) matrix = box_transforms.multiply(matrix, turned(own.turn));
        matrix = box_transforms.multiply(matrix, translation(x - own.anchor[0], y - own.anchor[1], 0));
    }
    const list = style.get(.transform);
    if (list == .transform_list) if (try list.transform_list.usedMatrix(allocator, size)) |own| {
        matrix = box_transforms.multiply(matrix, own);
    };
    return box_transforms.multiply(matrix, translation(-box.x - origin[0], -box.y - origin[1], -origin[2]));
}

fn origin3(allocator: Allocator, style: *const ComputedStyle, size: [2]f64) Allocator.Error![3]f64 {
    return switch (style.get(.transform_origin)) {
        .transform_origin => |given| try given.usedLengths(allocator, size),
        // The initial value, 50% 50%.
        else => .{ size[0] / 2, size[1] / 2, 0 },
    };
}

/// The `transform-origin` of `style`, from the corner of its reference box.
pub fn originOf(allocator: Allocator, style: *const ComputedStyle, box: Reference) Allocator.Error![2]f64 {
    const own = try origin3(allocator, style, .{ box.width, box.height });
    return own[0..2].*;
}

fn turned(degrees: f64) Matrix {
    // (Exact for a quarter.)
    const quarter = @mod(degrees, 360) / 90;
    const angle = std.math.degreesToRadians(degrees);
    const c: f64 = if (quarter == 1 or quarter == 3) 0 else @cos(angle);
    const s: f64 = if (quarter == 0 or quarter == 2) 0 else @sin(angle);
    return .{ c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
}

/// The matrix that the boxes in an element of `style` are seen through, from its reference box `box` (CSS Transforms 2 4.1, "perspective matrix"):
/// null without `perspective`.
pub fn perspectiveOf(allocator: Allocator, style: *const ComputedStyle, box: Reference) Allocator.Error!?Matrix {
    const depth = switch (style.get(.perspective)) {
        .length => |length| length.value,
        .number => |number| number,
        else => return null,
    };
    const given = style.get(.perspective_origin);
    const origin: [2]f64 = (if (given == .image_position) try box_transforms.usedPerspectiveOrigin(given.image_position, allocator, .{ box.width, box.height }) else null) orelse .{ box.width / 2, box.height / 2 };
    // "Values less than 1px must be treated as 1px for rendering".
    var matrix = translation(0, 0, 0);
    matrix[2 * 4 + 3] = -1 / @max(1, depth);
    const x = box.x + origin[0];
    const y = box.y + origin[1];
    return box_transforms.multiply(box_transforms.multiply(translation(x, y, 0), matrix), translation(-x, -y, 0));
}

fn translation(x: f64, y: f64, z: f64) Matrix {
    return .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1 };
}

/// The matrix of `translate`, `rotate` or `scale`.
fn individual(allocator: Allocator, value: *const transform_values.Transform, size: [2]f64) Allocator.Error!?Matrix {
    var arguments = value.components;
    for (&arguments, 0..) |*number, i| {
        const basis: ?f64 = if (value.kind == .translate and i < 2) size[i] else null;
        number.* = try number.compute(allocator, .{ .percentage_basis = basis });
    }
    defer for (arguments) |number| number.unref();
    const function: functions.Function = .{ .allocator = allocator, .computed = true, .kind = switch (value.kind) {
        .translate => .translate3d,
        .rotate => .rotate3d,
        .scale => .scale3d,
    }, .arguments = if (value.kind == .rotate) &arguments else arguments[0..3] };
    return box_transforms.matrixOf(&.{function});
}
