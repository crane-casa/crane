//! What is above what at a point: in the order in which the parts of a stacking context are painted (CSS 2 Appendix E), and not in that of the page's
//! source. A click on a floated image went to the paragraph after it, whose box is drawn under the image.
//!
//! The rows are in sel667_above.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn above() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_above.js"));
    const answer = try page.evaluate("above()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a float is above the block beside it, what stands on a line above both, and a table's row nowhere" {
    try helpers.onFreshThread(above);
}
