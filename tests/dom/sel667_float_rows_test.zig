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
    shapes.mark(path.commands.items, &rows);
    try std.testing.expectApproxEqAbs(@as(f32, 100), rows[49].right, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), rows[50].left, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 50 + @sqrt(50.0 * 50.0 - 40.0 * 40.0)), rows[9].right, 0.05);
    try shapes.grow(std.testing.allocator, &rows, 10);
    try std.testing.expectApproxEqAbs(@as(f32, 110), rows[49].right, 0.05);
}
