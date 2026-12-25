//! The text of a drawing (SVG 2 11; GitHub #1167): its box was one of nothing, no point found it, and the methods that tell where its letters are
//! were not there.
//!
//! parse2_svg_text_cases.js holds the drawings and the answers, and says how many are others.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_svg_text_cases.js");

fn texts() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0 wrong", answer);
}

test "the letters of a drawing are where the browsers have them (GitHub #1167)" {
    try helpers.onFreshThread(texts);
}
