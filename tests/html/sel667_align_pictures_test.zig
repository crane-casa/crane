//! `align` on a picture, a frame and an image button, whose `middle` puts the middle of the picture on the base line of the text (HTML 15.4.3; GitHub #1519):
//! the logo at the head of many projects' descriptions. It stood on the line, and `bottom` and `absbottom` stood where the other one does.
//!
//! The rows are in sel667_align_pictures.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn ask(comptime question: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_align_pictures.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn attributes() !void {
    try ask("alignedPictures()");
}

fn boxes() !void {
    try ask("middleOnBaseline()");
}

test "align on a picture, a frame and an image button puts it where each value says" {
    try helpers.onFreshThread(attributes);
}

test "vertical-align: -webkit-baseline-middle puts the middle of a box on the base line around it" {
    try helpers.onFreshThread(boxes);
}
