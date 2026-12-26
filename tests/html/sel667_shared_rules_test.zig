//! Rules of layout that Chrome and Firefox share and that Crane did not have (GitHub #1540). Pages that a seed wrote were asked of all three, and each row here is
//! the smallest page of one that the two agreed on against Crane: a line break in a flex container was an item of its own, so that the words around it stood
//! side by side, and a picture in a link with `vertical-align: top` stood above its line.
//!
//! The rows are in sel667_shared_rules.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_shared_rules.js"));
    const answer = try page.evaluate("sharedRules()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "margins, lines, floats, line breaks between items and ratios are as Chrome and Firefox have them both" {
    try helpers.onFreshThread(rows);
}
