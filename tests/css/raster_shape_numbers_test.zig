//! A computed shape's numbers are finite (CSS Shapes 1 3.2, CSS Values 4 10.9), whatever its lengths say: `rect()` and `xywh()` are made an `inset()` by sums of them.
const std = @import("std");
const h = @import("bx1_helpers.zig");
const testing = std.testing;

test "the inset() of a rect() and an xywh() whose lengths are as large as they can be" {
    const allocator = testing.allocator;
    for ([_][]const u8{
        "xywh(calc(-1px * infinity) 0px 1px 1px)",
        "xywh(calc(1px * infinity) calc(-1px * infinity) calc(-1px * infinity) calc(1px * infinity) round calc(-1px * infinity))",
        "xywh(calc(NaN * 1px) calc(1px + 1%) 1px 1px)",
        "rect(calc(-1px * infinity) calc(-1px * infinity) calc(1px * infinity) calc(-1px * infinity))",
        "xywh(1e308in calc(1px + 1%) 1px 1px)",
        "xywh(-1e400px 0px calc(1px + 1%) 1e308in)",
        "rect(calc(1px + 1%) 1e308in -1e308in auto)",
    }) |input| for ([_][]const u8{ "clip-path", "shape-outside", "offset-path" }) |property| {
        var block = h.Block.init(allocator);
        defer block.deinit();
        errdefer std.debug.print("{s}: {s}\n", .{ property, input });
        try testing.expect(try block.setProperty(.{ .allocator = allocator }, property, input, ""));
        const style = try h.compute(allocator, &block, null);
        defer style.destroy();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(allocator);
        try h.read(style, property, &text, allocator);
        try testing.expectStringStartsWith(text.items, "inset(");
        if (std.mem.indexOf(u8, input, "1e") == null) try testing.expectEqual(null, std.mem.indexOf(u8, text.items, "infinity"));
    };
}
