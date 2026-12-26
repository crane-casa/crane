//! In quirks mode and in limited quirks mode a line has no strut, and an inline box makes it no higher unless it has a text of its own there, or a border or a
//! padding at one of its sides (Quirks Mode 3.3 and 3.4; GitHub #1434). A line with only an image was 4 px higher than the image, as it is with a doctype, so each
//! such row of an old page or a mail stood lower than in a browser.
//!
//! The rows are in sel667_line_quirks.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_line_quirks.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("lineQuirks()", "ok");
}

test "in the two quirks modes a line is as high as what stands on it, and in no quirks mode it has a strut" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("lineQuirkSteps()",
        \\an image: 30 30
        \\an empty text: 30 30
        \\a word: 30 30
        \\a space that collapses: 30 30
        \\one that does not: 30 30
        \\beside the link: 45 45
        \\nothing: 30 30
        \\a padding: 30 30
        \\a higher line: 50 50
        \\no padding: 30 30
        \\a br behind it: 30 30
        \\a word before that: 50 50
        \\no image: 50 50
        \\a br alone: 50 50
        \\nothing at all: 0 0
    );
}

test "a line in the two quirks modes is higher or lower with what comes to stand on it, and with what goes" {
    try helpers.onFreshThread(steps);
}
