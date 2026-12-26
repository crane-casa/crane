//! The resolved values of `grid-template-columns` and `grid-template-rows` are the tracks as they are laid out (CSS Grid 2 7.2.6): each of them, implicit
//! ones too, with its size in px. Pages count the columns that a grid has by them, for `repeat(auto-fill, ...)` says no number.
//!
//! The rows are in flex512_grid_tracks.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime question: []const u8, comptime wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_grid_tracks.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(wanted, answer);
}

fn tracks() !void {
    try check("tracks()", "ok");
}

fn counted() !void {
    try check("counted()", "3 | 5 | 7 | 7 | 2 | none / 1fr 1fr | 1fr 1fr");
}

test "a grid container's columns and rows are resolved to the sizes that they are laid out with, with the names of its lines" {
    try helpers.onFreshThread(tracks);
}

test "a page counts the columns of a grid after each change of it" {
    try helpers.onFreshThread(counted);
}
