//! A box that is placed by an anchor goes out of sight with it, and what else `position-visibility` says (GitHub #2408; CSS Anchor Positioning 1 6.6). Crane showed it always: a menu
//! or a tooltip stood beside the list that its button had been scrolled out of, and took the clicks there.
//!
//! The rows are in sel667_anchored_sight.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_anchored_sight.js"));
    try page.run("globalThis.said = 'nothing'; sightAnswers().then((text) => { said = text; }, (e) => { said = String(e); })");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a box that is placed by an anchor is not seen while the anchor is not" {
    try helpers.onFreshThread(rows);
}
