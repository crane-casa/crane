//! `align-content` moves all that is in a block container, as one, to the middle or the end of its content box (CSS Align 3 5.1.1; GitHub #1390): it did nothing,
//! and pages use it as the short way to centre something.
//!
//! The rows are in sel667_align_content.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_align_content.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("contentsPlaced()", "ok");
}

test "what is in a block stands where its align-content says, where it has room there, and can be scrolled to" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("contentSteps()",
        \\first: 0 100, 0, 30, 100
        \\center: 0 100, 40, 70, 100
        \\higher: 0 140, 60, 90, 140
        \\as high as it is: 0 40, 10, 40, 40
        \\at least: 0 60, 20, 50, 60
        \\end: 0 60, 30, 60, 60
        \\a higher one: 0 70, 10, 70, 70
        \\no room: 0 30, 10, 70, 30
        \\unsafe: 0 30, -30, 30, 30
        \\room: 0 90, 30, 90, 90
        \\one more: 0 90, 20, 90, 90
        \\it is gone: 0 90, 30, 90, 90
        \\padding: 0 110, 40, 100, 110
        \\normal: 0 110, 20, 80, 110
        \\no padding: 0 90, 0, 60, 90
        \\start: 0 90, 10, 70, 90
        \\of a context: 0 90, 10, 70, 90
    );
}

test "the contents of a block follow its height, theirs and what align-content says" {
    try helpers.onFreshThread(steps);
}
