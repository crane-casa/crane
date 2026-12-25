//! Lines that end beside the end of an inline box (CSS 2 9.4.2, 8): the padding, the border and the margin that the box has there stand on the line behind
//! its last word, and one that they have no room on is not the word's (GitHub #1337). A line kept the word and let them out of the box around it.
//!
//! The rows are in sel667_line_edges.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn edges() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_line_edges.js"));
    const answer = try page.evaluate("edges()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a line has room for what an inline box has at its end behind the last word, or the word goes to the next one" {
    try helpers.onFreshThread(edges);
}
