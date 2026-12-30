//! An item of a flex or a grid container that its contents hold, with a percentage of its height in it (GitHub #1601): the percentage is of the height that the item would have without the limit, and the contents hold it as
//! they are in that. Crane had asked how high they are with every percentage as `auto`, and a grid, a flex container or a table in no height at all.
//!
//! The rows are in sel667_held_items.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_held_items.js"));
    for ([_][]const u8{ "heldRows()", "heldContentRows()" }) |asked| {
        const answer = try page.evaluate(asked);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings("ok", answer);
    }
}

test "an item that its contents hold is as high as they are in the height that it would have" {
    try helpers.onFreshThread(rows);
}
