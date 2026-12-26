//! What a font size comes from, a keyword or a length, is a value that the elements in it have from it (CSS Fonts 4 2.5; GitHub #1490): a monospace text is
//! 13 px large in `medium` and 16 px in `16px`. An element whose size went from the one to the other and stayed as large told nobody below it, so its texts
//! kept the size that they had.
//!
//! The steps are in sel667_size_origins.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn steps() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_size_origins.js"));
    const answer = try page.evaluate("sizeOrigins()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\nothing: 13px
        \\16px: 16px
        \\an element beside it that says nothing: 13px
        \\nothing again: 13px
        \\16px once more: 16px
        \\medium: 13px
        \\16px around it: 16px
        \\medium around it: 13px
        \\18px: 18px
        \\large, which is 18px: 16px
        \\18px again: 18px
        \\a variable of 16px: 16px
        \\the variable is no size: 13px
        \\the variable is medium: 13px
        \\the variable is 16px again: 16px
        \\by the shorthand: 13px
        \\and 16px by it: 16px
        \\all of it unset: 13px
    , answer);
}

test "a monospace text goes with what the size around it comes from, also where that stays as large" {
    try helpers.onFreshThread(steps);
}
