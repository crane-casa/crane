//! ::details-content: the box of what a details element holds beside its summary has the style that a page says for it, and what is in it inherits from that (CSS Pseudo 4 4.4.1, HTML 15.5.5; GitHub
//! #717). A picture had none of it: css-pseudo and html/rendering/the-details-element compare such pages.
//!
//! The rows are in sel667_details_content.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn contents() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_details_content.js"));
    const answer = try page.evaluate("contentsSaid()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "the contents of a details element are in a box with a style of its own" {
    try helpers.onFreshThread(contents);
}
