//! The frames of a frameset have the rectangles that its rows and columns make (HTML 15.6; GitHub #1358): they had no boxes, their windows were 1024 by
//! 768 px, and no click by coordinates reached them.
//!
//! The rows are in sel667_framesets.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_framesets.js"));
    try page.run(source);
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("globalThis.said = framesets();", "ok");
}

test "a frame is where the rows and the columns of its set put it, and a point between two is on the set" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers(
        "globalThis.said = 'nothing'; frameSteps().then((steps) => { said = steps; });",
        "first - 100 294; cols 01 150 244; rows 01 150 244; no rows 01 150 244; border 1 150 250; page 1 150 350; list 01 50 150; one more - 50 150 300; " ++
            "one less 1 50 150; something else - 50 150",
    );
}

test "the frames follow their set and the window, and what is no frame has no place among them" {
    try helpers.onFreshThread(steps);
}
