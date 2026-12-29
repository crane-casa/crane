//! How far a box is scrolled for what lies on the other side of where it begins (CSS Overflow 3 3.3). What is at the left of a turned box, or above it, is at the right and below on the box
//! around it: a scroller had no room for it (GitHub #1711). And what is wholly beyond the right edge of a page that begins there can never be scrolled to, and made the page higher (GitHub #1716).
//!
//! The rows are in sel667_unreachable.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_unreachable.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

/// As in Chrome 160 and Firefox 162. Safari 27.3 has other numbers in three: it counts nothing beyond an `overflow-clip-margin` (row 19) and no fixed box in a turned one (row 27), and the
/// last one 50 px higher.
fn scrollers() !void {
    try answers("reach()",
        \\260 150
        \\260 150
        \\260 150
        \\260 100
        \\100 150
        \\150 100
        \\100 260
        \\260 100
        \\233 100
        \\100 100
        \\100 100
        \\240 130
        \\240 130
        \\100 100
        \\100 100
        \\250 140
        \\100 260
        \\100 100
        \\120 120
        \\100 150
        \\100 100
        \\260 150
        \\260 150
        \\260 100
        \\260 100
        \\260 150
        \\260 150
        \\260 150
        \\220 100
        \\100 150
        \\250 100
        \\260 100
    );
}

test "what a turned box has at its left or above counts where it is seen" {
    try helpers.onFreshThread(scrollers);
}

fn steps() !void {
    try answers("reachThen()", "100 100, 260 150, 360 150, 360 150, 360 120, 360 120, 120 100, 100 100");
}

test "a box that is turned after it was asked how far it is scrolled is asked again" {
    try helpers.onFreshThread(steps);
}

/// As in Chrome 160 and Safari 27.3; Firefox 162 counts all of them, in a page that begins at the left too.
fn pages() !void {
    try answers("page()",
        \\0 none
        \\0 none
        \\0 none
        \\0 5020
        \\300 5020
        \\0 none
        \\0 none
        \\0 none
        \\0 none
        \\0 5020
        \\0 5020
        \\0 5060
    );
}

test "a box that is wholly beyond the edge from which a page begins does not make the page higher" {
    try helpers.onFreshThread(pages);
}
