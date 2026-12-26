//! Where a line begins and ends (GitHub #1449): the spaces that a line is wrapped behind hang, so that a centred or right-aligned text with `white-space: pre-wrap` - a
//! text area - is set without them; the box of an inline element goes from where its content begins to where it ends, with the sides of what is in it; and the padding
//! that an element begins with has room on the line, or the line ends before the word that it is behind.
//!
//! The rows and the models are in sel667_line_sides.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_line_sides.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn rows() !void {
    try answers("lineSides()");
}

test "a line has room for the padding that an element begins with, and an element's box has the sides of what is in it" {
    try helpers.onFreshThread(rows);
}

fn behindBreaks() !void {
    try answers("floatsBehindBreaks()");
}

test "a float right behind a line break is at the top of the next line, whatever elements end behind it" {
    try helpers.onFreshThread(behindBreaks);
}

fn behindEdges() !void {
    try answers("keptBehindEdges()");
}

test "the kept spaces that an element begins with, behind a word that leaves its padding no room, are all on the line of that word" {
    try helpers.onFreshThread(behindEdges);
}

fn kept() !void {
    try answers("keptSpaces(1449, 400)");
}

test "a line is set without the spaces that it is wrapped behind, whatever its direction and its alignment are" {
    try helpers.onFreshThread(kept);
}

fn areas() !void {
    try answers("areaLines()");
}

test "the lines of a text area are set without the spaces that they are wrapped behind" {
    try helpers.onFreshThread(areas);
}

fn around() !void {
    try answers("boxesAround(1449, 400)");
}

test "the box of an inline element goes from the first thing in it on each line to the last one, with their margins" {
    try helpers.onFreshThread(around);
}
