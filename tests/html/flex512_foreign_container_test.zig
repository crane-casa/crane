//! What a foreignObject's ::before says of a container's size, while the drawing around it comes to be a size container and is none again (GitHub #1366, #1117). A
//! Debug build compares what the source says did not change with what it is, and stopped here: the foreignObject's own `container-type` was taken for a container's,
//! whose pseudo-elements are read apart.
//!
//! The page is in flex512_foreign_container.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_foreign_container.js"));
    const answer = try page.evaluate("foreignContainer()");
    defer testing.allocator.free(answer);
    // (Chrome 160 and Firefox 162.)
    try testing.expectEqualStrings("200px 100px 200px", answer);
}

test "what is said of a container in a foreignObject is of the drawing around it, not of the foreignObject, whatever that says" {
    try helpers.onFreshThread(widths);
}
