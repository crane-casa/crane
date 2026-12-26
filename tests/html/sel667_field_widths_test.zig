//! How wide `size` makes a text field and `cols` a text area (HTML 15.5.3 and 15.5.17), by their font.
//!
//! The rows, with Chrome's answers, are in sel667_field_widths.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_field_widths.js"));
    const answer = try page.evaluate("fieldWidthsSay()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a text field and a text area are as wide as so many average characters of their font, whatever its size is" {
    try helpers.onFreshThread(widths);
}
