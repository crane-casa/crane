//! The corners of a box as they are used (CSS Borders 4 3; GitHub #1199).
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// The corners of a box, `width` by `height`, of the declarations `text`: "8 radii" from the top left round, each across and down, or "none".
fn corners(allocator: Allocator, radius: []const u8, width: f64, height: f64) !?css.used_corners.Corners {
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, "border-radius", radius, "")) return error.Rejected;
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    return css.used_corners.of(allocator, style, width, height);
}

fn cases(allocator: Allocator) !void {
    for ([_]struct { []const u8, f64, f64, [4][2]f64 }{
        .{ "10px", 100, 60, .{ .{ 10, 10 }, .{ 10, 10 }, .{ 10, 10 }, .{ 10, 10 } } },
        .{ "1px 2px 3px 4px / 5px 6px 7px 8px", 100, 60, .{ .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, .{ 4, 8 } } },
        // Across of the width, down of the height.
        .{ "10%", 100, 60, .{ .{ 10, 6 }, .{ 10, 6 }, .{ 10, 6 }, .{ 10, 6 } } },
        .{ "calc(10% + 5px) 0", 100, 60, .{ .{ 15, 11 }, .{ 0, 0 }, .{ 15, 11 }, .{ 0, 0 } } },
        .{ "min(10%, 8px)", 100, 60, .{ .{ 8, 6 }, .{ 8, 6 }, .{ 8, 6 }, .{ 8, 6 } } },
        // One of no length one way is none.
        .{ "10px 5px / 0 5px", 100, 60, .{ .{ 0, 0 }, .{ 5, 5 }, .{ 0, 0 }, .{ 5, 5 } } },
        // The example of 3.3: "all corners need to be reduced by a factor 0.8 to make them fit".
        .{ "5px 20px 5px 20px", 60, 20, .{ .{ 4, 4 }, .{ 16, 16 }, .{ 4, 4 }, .{ 16, 16 } } },
        .{ "100px", 100, 60, .{ .{ 30, 30 }, .{ 30, 30 }, .{ 30, 30 }, .{ 30, 30 } } },
        .{ "80px 0 0 40px", 100, 60, .{ .{ 40, 40 }, .{ 0, 0 }, .{ 0, 0 }, .{ 20, 20 } } },
        .{ "calc(infinity * 1px)", 100, 60, .{ .{ 30, 30 }, .{ 30, 30 }, .{ 30, 30 }, .{ 30, 30 } } },
    }) |case| {
        const text, const width, const height, const expected = case;
        errdefer std.debug.print("{s}\n", .{text});
        const found = (try corners(allocator, text, width, height)) orelse return error.TestUnexpectedResult;
        for (expected, found.radii) |a, b| for (a, b) |x, y| try testing.expectApproxEqAbs(x, y, 1e-4);
        try testing.expectEqual([4]f64{ 1, 1, 1, 1 }, found.shapes);
    }
    for ([_][]const u8{ "0", "0%", "10px / 0" }) |text| {
        const found = try corners(allocator, text, 100, 60);
        try testing.expectEqual(null, found);
    }
    // A box of no size has no room for one.
    const flat = (try corners(allocator, "10px", 0, 60)) orelse return error.TestUnexpectedResult;
    try testing.expectEqual([2]f64{ 0, 0 }, flat.radii[0]);
}

test "the used corners of a box: percentages of it, and all smaller where two have no room" {
    try cases(testing.allocator);
}

test "the used corners of a box under every allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, cases, .{});
}

test "the shape of a corner is a number, whatever the style has for it" {
    const allocator = testing.allocator;
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    try testing.expect(try block.setProperty(.{ .allocator = allocator }, "border-radius", "10px", ""));
    try testing.expect(try block.setProperty(.{ .allocator = allocator }, "corner-shape", "bevel scoop superellipse(1.5) notch", ""));
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    const found = (try css.used_corners.of(allocator, style, 100, 60)) orelse return error.TestUnexpectedResult;
    try testing.expectEqual([4]f64{ 0, -1, 1.5, -std.math.inf(f64) }, found.shapes);
}
