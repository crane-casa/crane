//! The outline of a basic shape, as `clip-path` has one (CSS Shapes 1 3, CSS Shapes 2 3; CSS Masking 1 5.1): of a CSS box (layout_source.zig
//! `clipPathAt`; GitHub #1339) and of an element of a drawing (svg_geometry.zig). Which box the shape is about is theirs to say.
//!
//! Blink has it in BasicShape::GetPath and StyleShape::GetPath, WebKit in BasicShape::path, Gecko in ShapeUtils and SVGPathData. (Read for what they do
//! where the texts are silent; no code taken.)

const std = @import("std");
const css = @import("css");
const canvas_path = @import("canvas_path.zig");
const layout_source = @import("layout_source.zig");

const Allocator = std.mem.Allocator;
const Builder = canvas_path.Builder;
const Point = canvas_path.Point;
const Shape = css.shape_values.Shape;
const Value = css.style_values.Value;

/// Where the reference box is, and how large.
pub const Box = struct { x: f64, y: f64, width: f64, height: f64 };

/// The outline of `shape`, a computed one, about `box`, into `path`, and its fill rule. Of one that names a box and nothing more it is that box, with no
/// round corners.
pub fn outline(allocator: Allocator, shape: *const Shape, box: Box, path: *canvas_path.Path) Allocator.Error!canvas_path.FillRule {
    return outlineFrom(allocator, shape, box, null, path);
}

/// Which part of something so large the rectangle `shape` is (inset(), rect() and xywh()), a computed one; null for a shape of another kind.
pub fn partOf(allocator: Allocator, shape: *const Shape, width: f64, height: f64) ?Box {
    const lengths: Lengths = .{ .allocator = allocator, .whole = .{ width, height } };
    return lengths.inside(shape);
}

/// `outline`, where a round one that says no place of its own is about `middle`, from the corner of the box.
pub fn outlineFrom(allocator: Allocator, shape: *const Shape, box: Box, middle: ?Point, path: *canvas_path.Path) Allocator.Error!canvas_path.FillRule {
    const lengths: Lengths = .{ .allocator = allocator, .whole = .{ box.width, box.height } };
    const build: Builder = .{ .allocator = allocator, .path = path, .transform = canvas_path.Transform.identity.translate(box.x, box.y) };
    switch (shape.data) {
        .box => try build.rect(0, 0, box.width, box.height),
        .rect => |r| {
            const at = lengths.inside(shape).?;
            const width, const height = .{ at.width, at.height };
            const round = r.radii orelse return rectangle(build, at.x, at.y, width, height);
            var radii: [4]Point = undefined;
            for (&radii, round[0], round[1]) |*radius, across, down| radius.* = .{ .x = @max(0, lengths.along(across, 0)), .y = @max(0, lengths.along(down, 1)) };
            try build.roundRect(at.x, at.y, width, height, &radii);
        },
        .round => |r| {
            const at = if (r.position) |position| lengths.position(position) else middle orelse Point{ .x = box.width / 2, .y = box.height / 2 };
            const far: [4]f64 = .{ @abs(at.x), @abs(box.width - at.x), @abs(at.y), @abs(box.height - at.y) };
            var radii: [2]f64 = undefined;
            for (&radii, r.radii, 0..) |*radius, given, i| radius.* = switch (given) {
                .value => |value| if (r.ellipse) lengths.along(value, i) else lengths.diagonally(value),
                .extent => |extent| if (r.ellipse) switch (extent) {
                    .farthest_side, .farthest_corner => @max(far[2 * i], far[2 * i + 1]),
                    else => @min(far[2 * i], far[2 * i + 1]),
                } else switch (extent) {
                    .closest_side => std.mem.min(f64, &far),
                    .farthest_side => std.mem.max(f64, &far),
                    .closest_corner => std.math.hypot(@min(far[0], far[1]), @min(far[2], far[3])),
                    .farthest_corner => std.math.hypot(@max(far[0], far[1]), @max(far[2], far[3])),
                },
            };
            if (!r.ellipse) radii[1] = radii[0];
            build.ellipse(at.x, at.y, @max(radii[0], 0), @max(radii[1], 0), 0, 0, 2 * std.math.pi, false) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.IndexSizeError => {},
            };
        },
        .polygon => |p| {
            // (`round` of Shapes 2 cuts its corners, which no browser has yet.)
            for (p.points, 0..) |point, i| {
                const x = lengths.along(point[0], 0);
                const y = lengths.along(point[1], 1);
                if (i == 0) try build.moveTo(x, y) else try build.lineTo(x, y);
            }
            try build.closePath();
            return ruleOf(p.evenodd);
        },
        .path => |p| {
            var own: canvas_path.Path = .{};
            defer own.deinit(allocator);
            try canvas_path.buildFromPathData(allocator, &own, p.text.bytes);
            try path.appendTransformed(allocator, own.commands.items, build.transform);
            return ruleOf(p.evenodd);
        },
        .commands => |c| {
            try drawn(build, lengths, &c);
            return ruleOf(c.evenodd);
        },
    }
    return .nonzero;
}

fn rectangle(build: Builder, x: f64, y: f64, width: f64, height: f64) Allocator.Error!canvas_path.FillRule {
    try build.rect(x, y, width, height);
    return .nonzero;
}

fn ruleOf(evenodd: bool) canvas_path.FillRule {
    return if (evenodd) .evenodd else .nonzero;
}

/// The computed lengths of a shape in px, in a reference box as large as `whole`.
const Lengths = struct {
    allocator: Allocator,
    whole: [2]f64,

    /// The rectangle that `shape` is, from the corner of its reference box.
    fn inside(self: Lengths, shape: *const Shape) ?Box {
        if (shape.data != .rect) return null;
        // Computed, each of the three is an inset (3.1).
        var inset: [4]f64 = undefined;
        switch (shape.data.rect.coordinates) {
            .computed => |q| for (&inset, q, 0..) |*side, linear, i| {
                side.* = linear.px + linear.percentage / 100 * self.whole[1 - i % 2];
            },
            .specified, .computed_values => |q| for (&inset, q, 0..) |*side, value, i| {
                side.* = self.along(value, 1 - i % 2);
            },
        }
        return .{ .x = inset[3], .y = inset[0], .width = @max(self.whole[0] - inset[1] - inset[3], 0), .height = @max(self.whole[1] - inset[0] - inset[2], 0) };
    }

    /// Across (0) or down (1).
    fn along(self: *const Lengths, value: Value, axis: usize) f64 {
        return self.of(value, self.whole[axis]);
    }

    /// What is neither, a circle's radius: "sqrt(width^2 + height^2) / sqrt(2)" (3.1).
    fn diagonally(self: *const Lengths, value: Value) f64 {
        return self.of(value, std.math.hypot(self.whole[0], self.whole[1]) / std.math.sqrt2);
    }

    fn of(self: *const Lengths, value: Value, basis: f64) f64 {
        return switch (value) {
            .keyword => 0,
            .number => |n| n,
            .length => |length| if (length.unit == .percent) length.value / 100 * basis else length.value,
            else => layout_source.usedLength(self.allocator, value, basis),
        };
    }

    /// A <position> (css position_values.zig).
    fn position(self: *const Lengths, value: anytype) Point {
        return switch (value.data) {
            .computed => |axes| .{ .x = self.offset(axes[0], 0), .y = self.offset(axes[1], 1) },
            // (A computed shape has none of these.)
            .specified => .{ .x = 0, .y = 0 },
        };
    }

    /// How far a computed offset of a <position> is from the left or the top: one that a page gave from the other side is kept as that.
    fn offset(self: *const Lengths, value: anytype, axis: usize) f64 {
        const from_side = self.along(value.value, axis);
        return if (value.complement) self.whole[axis] - from_side else from_side;
    }

    /// A pair of a command: a place in the box, or so far from `from`.
    fn point(self: *const Lengths, value: anytype, from: Point) Point {
        return switch (value) {
            .position => |place| self.position(place),
            .pair => |pair| .{ .x = from.x + self.along(pair[0], 0), .y = from.y + self.along(pair[1], 1) },
        };
    }
};

/// The commands of a shape(), each from where the one before it ended (CSS Shapes 2 3.3 and 3.4).
fn drawn(build: Builder, lengths: Lengths, shape: *const @FieldType(@FieldType(Shape, "data"), "commands")) Allocator.Error!void {
    const origin: Point = .{ .x = 0, .y = 0 };
    var at = lengths.position(shape.origin);
    var began = at;
    // The control point that a smooth curve goes on from, and of which kind of curve it was.
    var control: ?struct { point: Point, cubic: bool } = null;
    try build.moveTo(at.x, at.y);
    for (shape.items) |*command| {
        const from = at;
        const before = control;
        control = null;
        const about = if (command.relative) from else origin;
        switch (command.endpoint) {
            .none => {},
            .point => |to| at = lengths.point(to, about),
            // "by" is from where it begins, and "to" in the box.
            .axis => |to| if (to == .value) {
                if (command.kind == .hline) at.x = about.x + lengths.along(to.value, 0) else at.y = about.y + lengths.along(to.value, 1);
            },
        }
        var controls: [2]Point = undefined;
        for (controls[0..command.control_count], command.controls[0..command.control_count]) |*to, given| {
            // "from start", "from end" and "from origin" say what a pair of lengths is from.
            to.* = lengths.point(given.point, switch (given.origin) {
                .start => from,
                .end => at,
                .origin => origin,
            });
        }
        switch (command.kind) {
            .move => {
                began = at;
                try build.moveTo(at.x, at.y);
            },
            .line, .hline, .vline => try build.lineTo(at.x, at.y),
            .curve => if (command.control_count == 2) {
                try build.bezierCurveTo(controls[0].x, controls[0].y, controls[1].x, controls[1].y, at.x, at.y);
                control = .{ .point = controls[1], .cubic = true };
            } else {
                try build.quadraticCurveTo(controls[0].x, controls[0].y, at.x, at.y);
                control = .{ .point = controls[0], .cubic = false };
            },
            .smooth => {
                // As SVG's S and T: from the last control point turned about the point where they meet, if the curve before is of that kind.
                const cubic = command.control_count == 1;
                const turned: Point = if (before) |last| (if (last.cubic == cubic) .{ .x = 2 * from.x - last.point.x, .y = 2 * from.y - last.point.y } else from) else from;
                if (cubic) {
                    try build.bezierCurveTo(turned.x, turned.y, controls[0].x, controls[0].y, at.x, at.y);
                } else {
                    try build.quadraticCurveTo(turned.x, turned.y, at.x, at.y);
                }
                control = .{ .point = if (cubic) controls[0] else turned, .cubic = cubic };
            },
            .arc => if (command.arc) |arc| {
                const radii: [2]f64 = if (arc.count == 2) .{ lengths.along(arc.radii[0], 0), lengths.along(arc.radii[1], 1) } else @splat(lengths.diagonally(arc.radii[0]));
                const turn = switch (arc.rotation) {
                    .literal => |angle| angle.degrees(),
                    .value => 0,
                };
                try canvas_path.appendSvgArc(build, from, radii[0], radii[1], turn, arc.large, arc.clockwise, at);
            },
            .close => {
                try build.closePath();
                at = began;
            },
        }
    }
}
