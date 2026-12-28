//! `text-box-trim` and `text-box-edge` through the whole browser (CSS Inline 3 6; GitHub #1495): the heights of a heading by its font's own measures, what a
//! script changes, and what is at a point beside the letters. Which line is trimmed is asked in full in src/platform/kit/html_layout/text_box_test.zig.
//!
//! The rows are in flex512_text_box.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn check(comptime question: []const u8, comptime wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("flex512_text_box.js"));
    const answer = try page.evaluate(question);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(wanted, answer);
}

test "a trimmed heading is as high as its capitals, or its letters without strokes above and below, whatever its font (CSS Inline 3 6.2, 6.3)" {
    // (Safari 27.3 has all twelve within a pixel: it has the ascent and the descent in whole ones there. So has Firefox 162, but for three of the four rows
    // with a whole line of Arial in them, which is 113 high there. Chrome 160 takes no `cap` alone, and has those two rows as `normal`; it has the other ten.)
    try check("textBoxHeights()",
        \\normal 37
        \\trim-both cap alphabetic 21
        \\trim-both ex alphabetic 14.7
        \\trim-both text 35.4
        \\trim-start cap 28.7
        \\trim-end text alphabetic 29.3
        \\normal 115
        \\trim-both cap alphabetic 68.8
        \\trim-both ex alphabetic 52.8
        \\trim-both text 111.7
        \\trim-start cap 91.6
        \\trim-end text alphabetic 92.2
    );
}

test "a script trims a box, and trims it no more: what is below it moves, and a border or a padding that comes between stops it (CSS Inline 3 6.2)" {
    // (The three browsers.)
    try check("textBoxChanges()", "120 true true 122 122");
}

test "a point above the letters of a trimmed box is none of it, and a range goes by the letters" {
    // (Firefox 162 and Safari 27.3. In Chrome 160 the box is found as far above itself as the line went before.)
    try check("textBoxPoints()", "u a a b true true");
}
