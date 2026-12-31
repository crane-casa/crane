//! Where a link begins that begins behind a space and whose text goes to the next line, and with it a badge that is positioned in it (GitHub #1675): on the line before where white space in the link stands
//! before the badge, as in Chrome 160, Firefox 162 and Safari 27.3. "The space collapses" with the one before the link (CSS Text 3 4.1.1), and nothing says on which side of a line's end the start of
//! an element is that stands between the two.
//!
//! The pages are in sel667_badges.js, which a browser runs as it stands. Each link is said as `x,line,width` for each of its pieces, in letters, and behind the strokes the badges.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn badges() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_badges.js"));
    const said = try page.evaluate("badges(badge_cases)");
    defer testing.allocator.free(said);
    // All rows are Chrome's but two: with a float before the badge the link begins as it does without one, as in Firefox and Safari, and the space that is kept at a line's end is as wide as the line has
    // room for it, as in Firefox. Where the badge comes first, or the space is in another element, Firefox and Safari begin the link on the line before as well.
    try testing.expectEqualStrings(
        \\a space, a badge, a space: 1,0,0 0,1,3 0,2,1 / 1,0
        \\without the last space: 1,0,0 0,1,3 0,2,1 / 1,0
        \\line breaks: 1,0,0 0,1,3 0,2,1 / 1,0 / 1,0
        \\two badges: 1,0,0 0,1,3 0,2,1 / 1,0 / 1,0
        \\in two boxes: 1,0,0 0,1,3 0,2,1 / 1,0
        \\the space in the outer one: 0,1,3 0,2,1 / 0,1
        \\a badge first: 0,1,3 0,2,1 / 0,1
        \\a space alone: 0,1,3 0,2,1
        \\nothing: 0,1,3 0,2,1
        \\with padding: 1,0,0 0,1,3 0,2,1 / 1,0
        \\behind a letter: 1,0,0 0,1,3 0,2,1 / 1,0
        \\a space that has no room: 3,0,0 0,1,3 0,2,1 / 3,0
        \\a float too: 1,0,0 0,1,3 0,2,1 / 3,0 / 1,0
        \\spaces kept: 2,0,1 0,1,4 0,2,1 / 2,0
        \\no wrapping in it: 0,1,5 / 0,1
        \\behind a line break: 0,1,4 0,2,1 / 0,1
    , said);
}

test "a badge that stands behind a space in a link is where the link begins, at the end of the line before its text" {
    try helpers.onFreshThread(badges);
}
