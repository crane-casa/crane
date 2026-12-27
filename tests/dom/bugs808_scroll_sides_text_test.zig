//! Whether a sheet's text may give an element a scroll margin or a scroll padding, for whoever brings an element into view and does not want to
//! read the declarations of the whole sheet for it (engine.maySetScrollSides; GitHub #1020).
const std = @import("std");
const testing = std.testing;
const css = @import("dom").style.css;

test "a text with a scroll-margin or a scroll-padding in it may put one on an element; other names that begin so do not" {
    for ([_]struct { bool, []const u8 }{
        .{ false, "" },
        .{ false, "a{color:red;overflow:scroll;scroll-behavior:smooth;scroll-snap-type:x mandatory}" },
        .{ true, "a{scroll-margin:1px}" },
        .{ true, "a{scroll-behavior:smooth;SCROLL-Margin-Block-Start:var(--header)}" },
        .{ true, "@media all{html{scroll-padding-top:4rem}}" },
        .{ true, "scroll-padding:0" },
        .{ false, ":focus{all:unset;margin:1px;padding:2px}" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[1]});
        try testing.expectEqual(row[0], css.block_text.says(row[1], .{ .scroll_sides = true }).scroll_sides);
    }
}
