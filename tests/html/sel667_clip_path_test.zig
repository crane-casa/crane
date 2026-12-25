//! What `clip-path` cuts off of a box is not there for a pointer, nor is what is in the box (CSS Masking 1 5; GitHub #1339): a menu that was closed with
//! `clip-path: inset(0 0 100% 0)` lay unseen over the page, and every click went to it.
//!
//! The rows are in sel667_clip_path.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_clip_path.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("clipped()", "ok");
}

test "a point that the clip path of a box leaves out is on what is behind it, for all that is in the box" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("clippedThen()", "p u p u u u p u p u p");
}

test "a box is clipped as its style says when somebody asks" {
    try helpers.onFreshThread(steps);
}
