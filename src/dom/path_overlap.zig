//! Whether a path has a part in a quadrilateral: of what it encloses, or of a line along it. A rectangle of a drawing is one in the coordinates
//! of a shape that is turned (dom.svg_geometry `elementsIn`; SVG 2 5.13.2).

const std = @import("std");
const canvas_path = @import("canvas_path.zig");

const Allocator = std.mem.Allocator;
const Command = canvas_path.Command;
const Point = canvas_path.Point;

/// A convex one: its corners, one after the other. Which way round they go does not matter.
pub const Quad = [4]Point;

/// Whether some of what `commands` enclose, by `rule`, is within `quad`: a side that both have is no part of either.
pub fn fillIsIn(allocator: Allocator, commands: []const Command, rule: canvas_path.FillRule, quad: Quad, flattening: canvas_path.Flattening) Allocator.Error!bool {
    var lines = try canvas_path.flatten(allocator, commands, flattening);
    defer lines.deinit(allocator);
    for (lines.subpaths.items) |span| {
        const vertices = lines.of(span);
        // (What a subpath encloses is closed, whether it is or not.)
        for (vertices, 0..) |from, i| if (goesThrough(quad, from.point, vertices[(i + 1) % vertices.len].point)) return true;
    }
    // None of its sides comes there: the quadrilateral is all within it, or all without.
    return canvas_path.isInside(allocator, commands, middle(quad), rule, flattening, 0);
}

/// Whether some of a line along `commands` that is `width` wide is within `quad`. Its ends and corners are round here.
pub fn strokeIsIn(allocator: Allocator, commands: []const Command, width: f64, quad: Quad, flattening: canvas_path.Flattening) Allocator.Error!bool {
    var lines = try canvas_path.flatten(allocator, commands, flattening);
    defer lines.deinit(allocator);
    for (lines.subpaths.items) |span| {
        const vertices = lines.of(span);
        if (vertices.len == 0) continue;
        const pieces = if (span.closed) vertices.len else @max(vertices.len - 1, 1);
        for (0..pieces) |i| if (distance(quad, vertices[i].point, vertices[(i + 1) % vertices.len].point) < width / 2) return true;
    }
    return false;
}

fn middle(quad: Quad) Point {
    return .{ .x = (quad[0].x + quad[1].x + quad[2].x + quad[3].x) / 4, .y = (quad[0].y + quad[1].y + quad[2].y + quad[3].y) / 4 };
}

/// On which side of the line from `a` to `b` the point is, and how far, times the length of that line.
fn side(a: Point, b: Point, p: Point) f64 {
    return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
}

/// Whether a part of the line from `a` to `b` is within `quad`, not on a side of it.
fn goesThrough(quad: Quad, a: Point, b: Point) bool {
    const inner = middle(quad);
    // The part of the line that is on the inner side of every side of the quadrilateral.
    var first: f64 = 0;
    var last: f64 = 1;
    for (quad, 0..) |corner, i| {
        const next = quad[(i + 1) % 4];
        const inwards: f64 = if (side(corner, next, inner) < 0) -1 else 1;
        const from = inwards * side(corner, next, a);
        const to = inwards * side(corner, next, b);
        if (from <= 0 and to <= 0) return false;
        if (from < 0) first = @max(first, from / (from - to));
        if (to < 0) last = @min(last, from / (from - to));
    }
    return first < last;
}

/// How far the line from `a` to `b` is from `quad` at the nearest; 0 where it comes to it.
fn distance(quad: Quad, a: Point, b: Point) f64 {
    if (goesThrough(quad, a, b)) return 0;
    var nearest = std.math.inf(f64);
    for (quad, 0..) |corner, i| nearest = @min(nearest, between(corner, quad[(i + 1) % 4], a, b));
    return nearest;
}

/// How far the line from `a` to `b` is from the one from `c` to `d`.
fn between(a: Point, b: Point, c: Point, d: Point) f64 {
    if (side(a, b, c) * side(a, b, d) < 0 and side(c, d, a) * side(c, d, b) < 0) return 0;
    return @min(@min(fromLine(a, b, c), fromLine(a, b, d)), @min(fromLine(c, d, a), fromLine(c, d, b)));
}

fn fromLine(a: Point, b: Point, p: Point) f64 {
    const x = b.x - a.x;
    const y = b.y - a.y;
    const length = x * x + y * y;
    const along = if (length > 0) std.math.clamp(((p.x - a.x) * x + (p.y - a.y) * y) / length, 0, 1) else 0;
    return std.math.hypot(a.x + along * x - p.x, a.y + along * y - p.y);
}

const testing = std.testing;

fn box(x: f64, y: f64, width: f64, height: f64) Quad {
    return .{ .{ .x = x, .y = y }, .{ .x = x + width, .y = y }, .{ .x = x + width, .y = y + height }, .{ .x = x, .y = y + height } };
}

test "path_overlap: what a triangle encloses, and the line around it" {
    const triangle = [_]Command{ .{ .move = .{ .x = 100, .y = 0 } }, .{ .line = .{ .x = 0, .y = 0 } }, .{ .line = .{ .x = 0, .y = 100 } } };
    // The quadrilateral; whether it has some of the inside, and of a line of ten.
    const rows = [_]struct { Quad, bool, bool }{
        // Within, away from every side.
        .{ box(20, 20, 10, 10), true, false },
        // On the long side, which is not drawn but closes the inside.
        .{ box(45, 45, 10, 10), true, false },
        // In the box around it, and beyond the long side.
        .{ box(70, 70, 10, 10), false, false },
        // On the upper side.
        .{ box(40, -2, 10, 4), true, true },
        // Beside the upper side, in its line alone.
        .{ box(40, -4, 10, 2), false, true },
        // Below that line's half, above.
        .{ box(40, -20, 10, 10), false, false },
        // It has one side of it.
        .{ box(0, -10, 100, 10), false, true },
        // Around all of it.
        .{ box(-10, -10, 200, 200), true, true },
        // Turned, with a corner in the inside.
        .{ .{ .{ .x = -10, .y = 50 }, .{ .x = -30, .y = 30 }, .{ .x = -10, .y = 10 }, .{ .x = 10, .y = 30 } }, true, true },
    };
    for (rows, 0..) |row, i| {
        errdefer std.debug.print("row {d}\n", .{i});
        try testing.expectEqual(row[1], try fillIsIn(testing.allocator, &triangle, .nonzero, row[0], .{}));
        try testing.expectEqual(row[2], try strokeIsIn(testing.allocator, &triangle, 10, row[0], .{}));
    }
}

test "path_overlap: a hole has nothing in it" {
    const ring = [_]Command{
        .{ .move = .{ .x = 0, .y = 0 } },   .{ .line = .{ .x = 90, .y = 0 } },  .{ .line = .{ .x = 90, .y = 90 } }, .{ .line = .{ .x = 0, .y = 90 } },
        .{ .move = .{ .x = 30, .y = 30 } }, .{ .line = .{ .x = 60, .y = 30 } }, .{ .line = .{ .x = 60, .y = 60 } }, .{ .line = .{ .x = 30, .y = 60 } },
    };
    try testing.expect(!try fillIsIn(testing.allocator, &ring, .evenodd, box(40, 40, 10, 10), .{}));
    try testing.expect(try fillIsIn(testing.allocator, &ring, .nonzero, box(40, 40, 10, 10), .{}));
    // As large as the hole.
    try testing.expect(!try fillIsIn(testing.allocator, &ring, .evenodd, box(30, 30, 30, 30), .{}));
    try testing.expect(try fillIsIn(testing.allocator, &ring, .evenodd, box(25, 40, 10, 10), .{}));
}
