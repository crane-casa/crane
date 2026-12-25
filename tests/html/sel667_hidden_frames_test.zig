//! The document of a frame that has no box has no viewport and no boxes itself, and nothing in it is seen or takes the focus, however many frames are between
//! (HTML "being rendered", CSSOM View; GitHub #787): it was laid out in a window of 1024 by 768 px, and its elements answered as if they were on screen.
//!
//! The rows are in sel667_hidden_frames.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_hidden_frames.js"));
    try page.run(source);
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("globalThis.said = hiddenFrames();", "ok");
}

test "nothing in the document of a frame that has no box has one, is seen or takes the focus" {
    try helpers.onFreshThread(rows);
}

fn events() !void {
    try answers(
        "globalThis.said = 'nothing'; hiddenFrameEvents().then((steps) => { said = steps; });",
        "hidden 0 0 0; seen 1 1 300; hidden 0 0 0; as large 0 0 300; hidden 0 0 0; narrower 0 0 0; seen 1 0 200; wider 1 0 250",
    );
}

test "a frame hears of the size that it is seen in, and nothing while it is hidden" {
    try helpers.onFreshThread(events);
}
