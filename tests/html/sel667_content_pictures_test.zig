//! An element whose `content` is a picture shows that in the place of what is in it (CSS Content 3 1.1; GitHub #1437): a logo in the place of a name. Its text was read as if it were seen, and a
//! canvas, a field or a frame was the picture too, which no browser has.
//!
//! The rows are in sel667_content_pictures.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn contents() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_content_pictures.js"));
    try page.run("placeContents()");
    try page.settle();
    for ([_][2][]const u8{ .{ "contentsOff()", "ok" }, .{ "contentSelected()", "[\"ac\",\"\"]" } }) |case| {
        const answer = try page.evaluate(case[0]);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(case[1], answer);
    }
}

test "a picture as an element's content stands in the place of its text, for those elements that show one" {
    try helpers.onFreshThread(contents);
}
