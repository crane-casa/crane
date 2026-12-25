//! A drawing with a viewBox alone is as wide as there is room for it, wherever it is, and a flex container shrinks it from there (GitHub #1277, #512): the two came
//! from two lanes, and a page's logo was 0 px wide between them.
//!
//! The rows are in sel667_drawing_places.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn places() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_drawing_places.js"));
    const answer = try page.evaluate("placesOff()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a drawing with a viewBox alone is where Chrome has it, in a row, a column, a line, beside a float and in a box as wide as it" {
    try helpers.onFreshThread(places);
}
