//! Where letters stand on their line. A superscript went up by a third of its own letters' size, not of those around it, and what was in it stayed on
//! the line: a line with a footnote was too low, and the rectangle of the footnote's link was beside it. And letters stood half a pixel lower than in
//! Chrome wherever their line was higher than they are by an odd number of pixels.
//!
//! The rows are in sel667_raised.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime question: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_raised.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn raised() !void {
    try check("raised()");
}

fn placed() !void {
    try check("placed()");
}

test "what is in a raised element is raised with it, and a superscript by the size of the text around it" {
    try helpers.onFreshThread(raised);
}

test "the letters of a line, and those of a form control, stand on whole pixels of it, as in Chrome" {
    try helpers.onFreshThread(placed);
}
