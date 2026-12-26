//! Tables (GitHub #512; CSS Tables 3): how wide their columns and how high their rows are, where each part is, what the rest of the platform reads of that, and
//! that a table that a script changed is laid out as a new one is.
//!
//! The rows, with the browsers' answers, are in sel667_tables.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_tables.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn places() !void {
    try answers("tables()");
}

test "the parts of a table are where Chrome and Firefox have them" {
    try helpers.onFreshThread(places);
}

fn reads() !void {
    try answers("tableReads()");
}

test "a table's box is its wrapper's, which has no border, and its height is the table's without its captions" {
    try helpers.onFreshThread(reads);
}

fn hits() !void {
    try answers("tableHits()");
}

test "a point between two cells is on their table" {
    try helpers.onFreshThread(hits);
}

fn changes() !void {
    for ([_][]const u8{ "tableChanges(512, 300)", "tableChanges(5120, 300)", "tableChanges(1372, 300)", "tableChanges(37, 300)" }) |source| try answers(source);
}

test "a table that a script changes is laid out as a new one" {
    try helpers.onFreshThread(changes);
}
