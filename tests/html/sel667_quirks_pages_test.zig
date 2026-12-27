//! Pages without a doctype (GitHub #1732, #1746, #1747): the default margin above the first heading or paragraph of a body or a cell is left out (HTML 15.3.9), the body
//! fills the window less the margins that came through it, a height in percent is of the page and not of the window, and the body says how high that is.
//!
//! The rows, with the browsers' answers, are in sel667_quirks_pages.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectAnswer(call: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_quirks_pages.js"));
    const answer = try page.evaluate(call);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try expectAnswer("quirksRows()", "ok");
}

test "in a page without a doctype margins, heights and the sizes of the window are those of quirks mode" {
    try helpers.onFreshThread(rows);
}

fn standard() !void {
    try expectAnswer("standardRows()",
        \\16+20, 16 16
        \\16+0, 16 16
        \\24+20 in 8+52, 16 16
        \\44+0 in 8+36, 16 16
        \\20+10, body 20+10, page 300
        \\20+0, body 20+0, page 300
        \\0
        \\0
        \\0
        \\0
        \\body 384 400 384 400, html 400 300 400 416
        \\body 384 100 384 400, html 400 300 400 408
        \\body 384 100 384 400, html 400 300 400 300
        \\body 0 0 0 0, html 400 300 400 300
        \\body 0 0 0 0, html 400 300 400 300
    );
}

test "a page with a doctype has none of it, and its html element says the size of the window though it is not shown" {
    try helpers.onFreshThread(standard);
}

fn steps() !void {
    try expectAnswer("quirksSteps()", "ok");
}

test "what comes beside a paragraph or into it gives it the margins at once that it has in a page made so" {
    try helpers.onFreshThread(steps);
}

fn heights() !void {
    try expectAnswer("quirksHeights()", "284/284 260/260 250/250 247/247 147/147 50/50 147/147 184/184 284/284");
}

test "a box of all the page's height, and one that is stretched, are others when the body, the html element or the frame changes" {
    try helpers.onFreshThread(heights);
}
