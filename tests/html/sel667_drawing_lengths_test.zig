//! A length of a drawing that is a percentage, as a script reads it, is of the box that the page has laid out for the outermost svg element (SVG 2 4.5.2 and 8.9; GitHub #1710). It was of the window
//! where that element has its size from the page - by a percentage, by its style or by none - and what a script laid out by these numbers stood in the wrong place.
//!
//! The rows are in sel667_drawing_lengths.js, which a browser runs as it stands: Chrome 160 has each of them, and Firefox 162 all but two (the svg element's own width with a `viewBox`, and what is
//! zoomed). Safari 27.3 has 0 for a percentage until somebody has asked for a box of the page.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_drawing_lengths.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("lengths()",
        \\50%: 100 100, 20 10 100 50, 15.81
        \\100%: 400 100, 40 10 200 50, 29.15
        \\no width: 300 100, 30 10 150 50, 22.36
        \\neither: 300 150, 30 15 150 75, 23.72
        \\px: 200 100, 20 10 100 50, 15.81
        \\px, and another width in its style: 200 100, 12 10 60 50, 11.05
        \\of its style alone: 100 60, 10 6 50 30, 8.25
        \\held: 800 100, 40 10 200 50, 29.15
        \\with paddings: 200 100, 20 10 100 50, 15.81
        \\with paddings in it: 200 100, 17.8 7.8 89 39, 13.74
        \\viewBox: 100 100, 4 2 20 10, 3.16
        \\not shown: 0 100, 0 0 0 0, 0
        \\an item: 300 100, 30 10 150 50, 22.36
        \\twice as large: 100 100, 20 10 100 50, 15.81
        \\zoomed: 50 100, 10 10 50 50, 10
        \\in another: 100 50, 10 5 50 25, 7.91
        \\of a list: 20 40 10
    );
}

test "a percentage in a drawing is of the box that the page has laid out for it" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("lengthsThen()", "100 150 75 50 30%");
}

test "a percentage in a drawing goes along with the box around that" {
    try helpers.onFreshThread(steps);
}

/// How often the page was laid out for a read of a percentage in the drawing `kind`, after a change of the page.
fn expectLayouts(kind: []const u8, count: u64) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_drawing_lengths.js"));
    try page.run(kind);
    const its_platform = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform;
    const passes = platform.adapter.layoutPasses(its_platform);
    const width = try page.evaluate("document.querySelector('rect').width.baseVal.value");
    defer testing.allocator.free(width);
    try testing.expectEqualStrings("100", width);
    try testing.expectEqual(passes + count, platform.adapter.layoutPasses(its_platform));
}

fn counted() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try expectLayouts("around().innerHTML = drawing('width=200 height=100')", 0);
    try expectLayouts("around().innerHTML = drawing('width=50% height=100')", 1);
}

test "the page is laid out for a percentage in a drawing where the drawing has its size from the page, and else not" {
    try helpers.onFreshThread(counted);
}
