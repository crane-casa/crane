//! What puts the baseline of a box where it is (GitHub #1439): the last thing in an inline-block that scrolls - `overflow: hidden` is enough, as where a title is cut
//! with an ellipsis - or a text area there, puts it on its own bottom margin edge (CSS Box Alignment 3 9.1), and a box to tick or a button without a line has none for
//! the box around it. What stands beside such a chip, tab or label was 8 to 28 px too high or too low.
//!
//! The rows are in sel667_inner_baselines.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_inner_baselines.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn controls() !void {
    try answers("innerBaselines()");
}

test "a control and a scroller give the box around them the baseline that they have, or none, by where they stand" {
    try helpers.onFreshThread(controls);
}

fn aligned() !void {
    try answers("alignedFields()");
}

test "`align-content` moves what is in a file's field, and what stands beside that" {
    try helpers.onFreshThread(aligned);
}

fn scrollers() !void {
    try answers("scrollerBaselines()");
}

test "what scrolls at the end of an inline-block puts its baseline on its own bottom margin edge, whatever changes in it" {
    try helpers.onFreshThread(scrollers);
}

fn own() !void {
    try answers("ownBaselines()");
}

test "a flex or a grid container and a table that scroll stand on their line, and a block container that does on its bottom margin edge" {
    try helpers.onFreshThread(own);
}
