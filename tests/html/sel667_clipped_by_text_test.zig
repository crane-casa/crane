//! A `<clipPath>` with a `<text>` in it leaves what the letters leave, of an element of HTML too (CSS Masking 1 5.1; GitHub #1715). Nobody measured the letters there, and the whole element was
//! taken for clipped away: a click went to what is behind it.
//!
//! The rows are in sel667_clipped_by_text.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// As in Chrome 160 and Firefox 162, whose letters are the same; Safari 27.3 has them in another font, a row of points less high.
fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_clipped_by_text.js"));
    const answer = try page.evaluate("clippedByText()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\1125 from 2,2 to 178,98
        \\120 from 42,14 to 70,70
        \\none
        \\156 from 10,10 to 70,70
    , answer);
}

test "an element of HTML that a text clips is there where the letters leave it" {
    try helpers.onFreshThread(rows);
}
