//! The rows of a float's shape (dom/float_shapes.zig; GitHub #1808).

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const shapes = dom.float_shapes;

test "a circle, its margin, and what is outside of the box" {
    var path: dom.canvas_path.Path = .{};
    defer path.deinit(std.testing.allocator);
    const build: dom.canvas_path.Builder = .{ .allocator = std.testing.allocator, .path = &path, .transform = .identity };
    try build.ellipse(50, 50, 50, 50, 0, 0, 2 * std.math.pi, false);
    var rows: [100]platform.ShapeRow = @splat(shapes.nothing);
    shapes.mark(path.commands.items, &.{ .width = 100, .height = 100 }, &rows);
    try std.testing.expectApproxEqAbs(@as(f32, 100), rows[49].right, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), rows[50].left, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 50 + @sqrt(50.0 * 50.0 - 40.0 * 40.0)), rows[9].right, 0.05);
    try shapes.grow(std.testing.allocator, &rows, 10);
    try std.testing.expectApproxEqAbs(@as(f32, 110), rows[49].right, 0.05);
}

test "beside lines that go down the rows are columns, from the side where the first line is" {
    // A triangle in a box of 40 by 20: its right angle is at the top left, and it reaches 40 across and 20 down.
    var path: dom.canvas_path.Path = .{};
    defer path.deinit(std.testing.allocator);
    const build: dom.canvas_path.Builder = .{ .allocator = std.testing.allocator, .path = &path, .transform = .identity };
    try build.moveTo(0, 0);
    try build.lineTo(40, 0);
    try build.lineTo(0, 20);
    try build.closePath();
    const Case = struct { turn: platform.ShapeLines, first: [2]f32, last: [2]f32 };
    for ([_]Case{
        // From the left: the first column is as high as the box.
        .{ .turn = .{ .crosses = true }, .first = .{ 0, 20 }, .last = .{ 0, 0.5 } },
        .{ .turn = .{ .crosses = true, .from_right = true }, .first = .{ 0, 0.5 }, .last = .{ 0, 20 } },
        // The lines begin at the bottom.
        .{ .turn = .{ .crosses = true, .from_below = true }, .first = .{ 0, 20 }, .last = .{ 19.5, 20 } },
    }) |case| {
        var rows: [40]platform.ShapeRow = @splat(shapes.nothing);
        shapes.mark(path.commands.items, &.{ .turn = case.turn, .width = 40, .height = 20 }, &rows);
        for ([2][2]f32{ case.first, case.last }, [2]platform.ShapeRow{ rows[0], rows[39] }) |wanted, row| {
            try std.testing.expectApproxEqAbs(wanted[0], row.left, 0.01);
            try std.testing.expectApproxEqAbs(wanted[1], row.right, 0.01);
        }
    }
}
