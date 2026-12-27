//! An animation between two values that have nothing between them - paths of other commands, a path and none, a colour and none - has the first
//! until the middle and the second one from there (GitHub #1197). It had no effect at all.
//!
//! "If an animation is specified and the lists of path data commands do not have the same structure, then the values must be interpolated using the
//! discrete animation type" (SVG 2 9.3.2). Chrome 159 and Firefox 162 were asked the same on 2026-12-25
//! (wpt-results/lanes/parse2/evidence/unlike-values-*.txt): the first five rows are both browsers', the next is Chrome's, for what cannot be added
//! "must not produce an effect value" (9.3.2), and the others are Firefox's, where `none` is a value of stroke-dasharray and of fill like any other: in
//! Chrome such an animation has no effect. The last is neither's: there is nothing that a colour could be added to (Chrome adds to black, Firefox to
//! transparent black).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The attribute, its own value, the animation's attributes, and what is seen a little after the begin, at both sides of the middle and before the
/// end of the four seconds.
const Row = struct { []const u8, []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "d", "M 40 40 L 60 40", "from='M 0 0 L 9 9' to='M 0 0 L 9 9 L 1 1'", "path(\"M 0 0 L 9 9\") | path(\"M 0 0 L 9 9\") | path(\"M 0 0 L 9 9 L 1 1\") | path(\"M 0 0 L 9 9 L 1 1\")" },
    .{ "d", "M 40 40 L 60 40", "from='' to=''", "none | none | none | none" },
    .{ "d", "M 40 40 L 60 40", "from='' to='M 0 0 L 9 9'", "none | none | path(\"M 0 0 L 9 9\") | path(\"M 0 0 L 9 9\")" },
    .{ "d", "M 40 40 L 60 40", "to=''", "path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | none | none" },
    // No path data at all, which is no value.
    .{ "d", "M 40 40 L 60 40", "from='x' to='y'", "path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\")" },
    // Nothing is added to nothing.
    .{ "d", "M 40 40 L 60 40", "from='' to='' additive=sum", "path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\")" },
    // Two that are empty have no sum either, though each is what the other is (GitHub #1776): Chrome 160 and WebKit 27.2; Firefox 162 has it of the other two properties.
    .{ "d", "M 40 40 L 60 40", "from='' by=''", "path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\")" },
    .{ "d", "M 40 40 L 60 40", "by=''", "path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\") | path(\"M 40 40 L 60 40\")" },
    .{ "stroke-dasharray", "7 7", "from=none by=none", "7px, 7px | 7px, 7px | 7px, 7px | 7px, 7px" },
    .{ "fill", "blue", "from=none by=none", "rgb(0, 0, 255) | rgb(0, 0, 255) | rgb(0, 0, 255) | rgb(0, 0, 255)" },
    .{ "d", "M 40 40 L 60 40", "values='M 0 0 L 9 9;;M 5 5 L 1 1'", "path(\"M 0 0 L 9 9\") | none | none | path(\"M 5 5 L 1 1\")" },
    .{ "stroke-dasharray", "7 7", "from=none to='4 2'", "none | none | 4px, 2px | 4px, 2px" },
    .{ "fill", "blue", "from=none to='rgb(0, 100, 0)'", "none | none | rgb(0, 100, 0) | rgb(0, 100, 0)" },
    .{ "fill", "blue", "from='rgb(100, 0, 0)' to=none", "rgb(100, 0, 0) | rgb(100, 0, 0) | none | none" },
    .{ "fill", "none", "to='rgb(0, 100, 0)'", "none | none | rgb(0, 100, 0) | rgb(0, 100, 0)" },
    .{ "fill", "none", "by='rgb(0, 100, 0)'", "none | none | none | none" },
};

fn unlike() !void {
    const page = try helpers.Page.open();
    defer page.close();
    for (rows) |row| {
        var buffer: [1024]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer,
            \\document.body.innerHTML = `<svg id=s><path id=p {s}="{s}"><animate attributeName="{s}" dur=4s fill=freeze {s} /></path></svg>`;
            \\s.pauseAnimations();
        , .{ row[0], row[1], row[0], row[2] }));
        try page.settle();
        const seen = try page.evaluate(try std.fmt.bufPrint(&buffer, "[0.01, 1.99, 2.01, 3.99].map((t) => (s.setCurrentTime(t), getComputedStyle(p).getPropertyValue('{s}'))).join(' | ')", .{row[0]}));
        defer testing.allocator.free(seen);
        testing.expectEqualStrings(row[3], seen) catch |err| {
            std.debug.print("{s} {s}\n", .{ row[0], row[2] });
            return err;
        };
    }
}

test "parse2_svg_unlike_values: an animation between two values that do not combine goes from the one to the other in the middle (GitHub #1197)" {
    try helpers.onFreshThread(unlike);
}
