//! What a foreignObject's ::before says of a container's size, while the drawing around it comes to be a size container and is none again, and how wide a drawing in
//! a size container is once its own style says so (GitHub #1366, #1117). The layout asks a drawing what it shows before it reads what changed in a container, and
//! the drawing's own style was taken for read with that: it stayed as wide as it was. (A Debug build compares what the source says did not change with what it is,
//! and stopped here.)
//!
//! The page is in flex512_foreign_container.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn sayWidths(comptime which: []const u8, want: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_foreign_container.js"));
    const answer = try page.evaluate(which ++ "()");
    defer testing.allocator.free(answer);
    // (Chrome 160 and Firefox 162.)
    try testing.expectEqualStrings(want, answer);
}

test "what is said of a container in a foreignObject is of the drawing around it, not of the foreignObject, whatever that says" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try sayWidths("foreignContainer", "200px 100px 200px");
        }
    }.run);
}

test "a drawing in a size container is as wide as its style says now, though what it shows was asked for before that was read" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try sayWidths("drawingInContainer", "200 300");
        }
    }.run);
}
