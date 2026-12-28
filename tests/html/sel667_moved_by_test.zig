//! An animation makes a stacking context of its element, as `will-change` with the names of its properties would, while it runs, waits or fills, though the values that it gives now move nothing (CSS Animations 1 3;
//! Web Animations 1 5.6). What is fixed in the element it holds while it runs or waits, and once it is over by its values alone.
//!
//! The rows are in sel667_moved_by.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn movedBy() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_moved_by.js"));
    const answer = try page.evaluate("movedBySaid()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "an animation of a transform, an opacity or a filter makes a stacking context while it runs, waits or fills, and holds what is fixed until it is over" {
    try helpers.onFreshThread(movedBy);
}
