//! Which elements a point is on (CSSOM View 5; GitHub #1742): those that have a part of the pixel that begins there. An element of one pixel that stands between two was at none that a mouse
//! can say, for `event.clientX` is a whole number: a client that clicks in its middle, and then asks what is at the place of the event, found the page behind it, and waited until its time was
//! over.
//!
//! The rows are in sel667_pixel.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_pixel.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

/// As in Chrome 160 and Safari 27.3, but for the box that is five times as large (Chrome leaves out its last pixel) and for the round clip (Safari has its corners too). Firefox 162 looks for the
/// point itself: the first row is `12: 29-29` there.
fn rows() !void {
    try answers("pixels()",
        \\11: 28-29, 12: 28-29
        \\20: 20-21
        \\nowhere
        \\nowhere
        \\20: 20-23
        \\20: 18-21
        \\20: 22-29, 21: 21-30, 22: 20-31, 23: 20-31, 24: 20-31, 25: 20-31, 26: 20-31, 27: 20-31, 28: 20-31, 29: 20-31, 30: 21-30, 31: 22-29
        \\20: 20-25, 21: 20-25, 22: 20-25, 23: 20-25
        \\20: 22-29, 21: 21-30, 22: 20-31, 23: 20-31, 24: 20-31, 25: 20-31, 26: 20-31, 27: 20-31, 28: 20-31, 29: 20-31, 30: 21-30, 31: 22-29
        \\nowhere
        \\18: 20-25, 19: 20-25, 20: 20-25, 21: 20-25, 22: 20-25, 23: 20-25
        \\22: 23-29, 23: 23-29, 24: 23-29
        \\18: 23-24, 19: 22-25, 20: 21-26, 21: 20-27, 22: 19-28, 23: 18-29, 24: 18-29, 25: 19-28, 26: 20-27, 27: 21-26, 28: 22-25, 29: 23-24
        \\20: 20-25, 21: 20-25, 22: 20-25, 23: 20-25, 24: 20-25, 25: 20-25
        \\20: 20-24, 21: 20-24, 22: 20-24
        \\23: 22-23
    );
}

test "a point is on each box that has a part of the pixel that begins there" {
    try helpers.onFreshThread(rows);
}

fn shared() !void {
    try answers("shared()", "19aw 20ba 21bw");
}

test "of two boxes that share a pixel the upper one is at it first" {
    try helpers.onFreshThread(shared);
}
