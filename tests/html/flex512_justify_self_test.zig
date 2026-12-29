//! Where a block with `justify-self` stands, and how wide it is (CSS Align 3 6.1.1; GitHub #1614).
//!
//! The rows, with the browsers' answers, are in flex512_justify_self.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_justify_self.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn places() !void {
    try answers("justifyBlocks()");
}

test "a block stands and is as wide as `justify-self` says, whatever it is" {
    try helpers.onFreshThread(places);
}

fn changes() !void {
    try answers("justifyChanges()");
}

test "a block with `justify-self` stands anew when a script changes it, what is in it or what is around it" {
    try helpers.onFreshThread(changes);
}
