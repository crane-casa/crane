//! Ranges of a media timeline (html_core.media.time_ranges; HTML 4.8.11.14): in order, and apart from one another.
const std = @import("std");
const testing = std.testing;
const time_ranges = @import("html_core").media.time_ranges;

fn expectRanges(added: []const [2]f64, expected: []const [2]f64) !void {
    var ranges: time_ranges.Ranges = .{};
    defer ranges.deinit(testing.allocator);
    for (added) |range| try ranges.add(testing.allocator, .{ .start = range[0], .end = range[1] });
    try testing.expectEqual(expected.len, ranges.list.items.len);
    for (expected, ranges.list.items) |want, is| try testing.expectEqual(time_ranges.Range{ .start = want[0], .end = want[1] }, is);
}

test "ranges are in order, and one with those that they touch" {
    try expectRanges(&.{}, &.{});
    try expectRanges(&.{ .{ 4, 5 }, .{ 0, 1 }, .{ 2, 3 } }, &.{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 } });
    try expectRanges(&.{ .{ 0, 1 }, .{ 2, 3 }, .{ 1, 2 } }, &.{.{ 0, 3 }});
    try expectRanges(&.{ .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 0.5, 2.5 } }, &.{ .{ 0, 3 }, .{ 4, 5 } });
    try expectRanges(&.{ .{ 1, 4 }, .{ 2, 3 } }, &.{.{ 1, 4 }});
    try expectRanges(&.{ .{ 2, 3 }, .{ 0, 9 } }, &.{.{ 0, 9 }});
}
