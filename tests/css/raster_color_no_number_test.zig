//! A colour that a mixture of endless ones leaves a channel of with no number (CSS Color 4 15.5 writes that `calc(NaN)`) is the same colour as itself: a style that has it has not changed when it is
//! worked out again.
const std = @import("std");
const css = @import("css");
const testing = std.testing;

test "a colour with a channel that is no number is the same as itself, and as no other" {
    const nan = std.math.nan(f64);
    const Components = css.color_spaces.Components;
    const first: Components = .{ .space = .srgb, .channels = .{ nan, 0, std.math.inf(f64) }, .alpha = nan };
    try testing.expect(first.eql(first));
    for ([_]Components{
        .{ .space = .srgb, .channels = .{ 0, 0, std.math.inf(f64) }, .alpha = nan },
        .{ .space = .srgb, .channels = .{ nan, nan, std.math.inf(f64) }, .alpha = nan },
        .{ .space = .srgb, .channels = .{ nan, 0, std.math.inf(f64) }, .alpha = 1 },
        .{ .space = .xyz_d65, .channels = .{ nan, 0, std.math.inf(f64) }, .alpha = nan },
    }) |other| {
        try testing.expect(!first.eql(other));
        try testing.expect(!other.eql(first));
    }
}
