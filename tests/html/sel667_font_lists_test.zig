//! Which font a list of families comes to (CSS Fonts 4 2.1; GitHub #1492): one that names a family which is not there, a generic one too, goes on to the next.
//!
//! The rows, with Chrome's answers, are in sel667_font_lists.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn lists() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_font_lists.js"));
    const answer = try page.evaluate("fontListsSay()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a text, and the units of its font, are of the first family in its list that there is a font for" {
    try helpers.onFreshThread(lists);
}
