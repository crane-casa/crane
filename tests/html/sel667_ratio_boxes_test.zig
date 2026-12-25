//! Which box of an element its `aspect-ratio` relates (CSS Sizing 4 4): the content box "always" where `auto` stands with the ratio, as the `width` and
//! `height` of a picture say it (GitHub #1505).
//!
//! The rows, with the browsers' answers, are in sel667_ratio_boxes.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn boxes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_ratio_boxes.js"));
    try page.run("document.body.innerHTML = '<img src=\"data:image/png,no\" alt=x>'");
    try page.settle();
    const answer = try page.evaluate("ratioSays()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "a ratio with `auto` is of the content box, and one that stands alone of the box that box-sizing names, as in Chrome and Firefox" {
    try helpers.onFreshThread(boxes);
}
