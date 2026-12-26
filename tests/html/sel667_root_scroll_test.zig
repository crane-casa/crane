//! How far a page scrolls, by its html element's margins and place (CSS Overflow 3 3.3; GitHub #1133): it was found from that element's box as if that stood
//! at 0, 0 and nothing were around it, so that the last lines of a page with `html { margin: 10px }` stayed out of view.
//!
//! The rows are in sel667_root_scroll.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_root_scroll.js"));
    const answer = try page.evaluate("rootScrolls()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a page is scrolled as far as its html element goes where its margins, its insets and its transform put it, and a fixed one not at all" {
    try helpers.onFreshThread(rows);
}
