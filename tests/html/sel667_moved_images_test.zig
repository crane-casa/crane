//! An image that a script took out of a frame or a popup, or made with the frame's constructor, and put into its own page keeps its picture when the frame goes
//! (GitHub #1546). It lost it, with nothing that said so: its natural size was 0 by 0, and a layout from nothing had it 0 by 0 where the page's own layout had its
//! box still.
//!
//! The page is in sel667_moved_images.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn moved() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_moved_images.js"));
    try page.run("globalThis.said = 'nothing'; movedImages().then((v) => { said = v; }, (e) => { said = String(e); });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\taken out of a frame: 64x32 true, 64x32, heard nothing
        \\made with its constructor: 64x32 true, 64x32, heard nothing
        \\on its way when the frame goes: 64x32 true, 64x32, heard load
        \\asked for after it was moved: 64x32 true, 64x32, heard load
        \\another picture after that: load, 64x32 true
    , answer);
}

test "an image that was moved out of a frame keeps its picture when the frame goes, and one on its way comes" {
    try helpers.onFreshThread(moved);
}
