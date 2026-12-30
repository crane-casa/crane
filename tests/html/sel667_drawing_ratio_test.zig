//! A drawing whose file says its height and a viewBox, or no size at all, where the style says another ratio (GitHub #1450): its width was held to be the file's own.
//!
//! The rows are in sel667_drawing_ratio.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn ratios() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_drawing_ratio.js"));
    try page.run("placeDrawings()");
    try page.settle();
    const answer = try page.evaluate("ratiosOff()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a drawing that says one of its sizes, or none, is as large by the ratio of its style as the browsers have it" {
    try helpers.onFreshThread(ratios);
}
