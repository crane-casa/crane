//! "Align descendants" (HTML 15.2; GitHub #1489): `<center>`, and `align` on a `<div>`, a row or a cell, put the blocks in them in the middle or at the right.
//!
//! The rows, with the browsers' answers, are in sel667_align_descendants.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_align_descendants.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn places() !void {
    try answers("alignDescendants()");
}

test "a block stands where the element around it aligns it" {
    try helpers.onFreshThread(places);
}

fn changes() !void {
    try answers("alignChanges()");
}

test "a block is aligned again when a script changes it, or what is around it" {
    try helpers.onFreshThread(changes);
}
