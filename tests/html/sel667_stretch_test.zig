//! A box whose size is `stretch` is as large as there is room for it, on either axis (CSS Sizing 3 4.2; GitHub #1395): it was as large as what is in it, and the
//! older names of it that style sheets have were no values at all.
//!
//! The rows are in sel667_stretch.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_stretch.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

fn rows() !void {
    try answers("stretched()", "ok");
}

test "a box with a stretched width, height, least or largest one fills what it is in, as in Chrome" {
    try helpers.onFreshThread(rows);
}

fn olderName() !void {
    try answers("stretched('-webkit-fill-available')", "ok");
}

test "-webkit-fill-available is the same" {
    try helpers.onFreshThread(olderName);
}

fn onLines() !void {
    try answers("stretchLines()", "ok");
}

test "an item whose size across its line is `stretch`, or its least or its largest one, is as large as the line lets it be" {
    try helpers.onFreshThread(onLines);
}

fn steps() !void {
    try answers("stretchSteps()",
        \\first: 5 0 190 100, 5 0 190 50
        \\higher: 5 0 190 150, 5 0 190 75
        \\wider: 5 0 240 150, 5 0 240 75
        \\padding above: 5 15 240 145, 5 15 240 72.5
        \\and below: 5 15 240 140, 5 15 240 70
        \\below alone: 5 0 240 145, 5 0 240 72.5
        \\neither: 5 0 240 150, 5 0 240 75
        \\a context of its own: 5 5 240 140, 5 5 240 70
        \\none: 5 0 240 150, 5 0 240 75
        \\no height: 5 0 240 0, 5 0 240 0
        \\a text in it: 5 0 240 10, 5 0 240 0
        \\a height: 5 0 240 80, 5 0 240 40
        \\no text: 5 0 240 80, 5 0 240 40
        \\a margin: 0 0 250 80, 0 0 250 40
        \\border: 1 21 250 40, 1 21 250 20
        \\gone: 0 0 250 80, 0 0 250 40
        \\of its contents: 0 0 250 0, 0 0 250 0
        \\stretch: 0 0 250 80, 0 0 250 40
        \\a float: 0 0 250 80, 0 0 250 40
        \\beside it: 30 0 220 80, 30 0 220 40
        \\a wider one: 50 0 200 80, 50 0 200 40
        \\no float: 0 0 250 80, 0 0 250 40
        \\least: 0 0 250 80, 0 0 250 40
        \\lower: 0 0 250 60, 0 0 250 30
        \\largest: 0 0 250 60, 0 0 250 30
        \\higher again: 0 0 250 90, 0 0 250 45
        \\on a line: 0 0 250 90, 0 0 250 45
        \\narrower: 0 0 100 90, 0 0 100 45
        \\in a wrapper: 0 0 100 40, 0 0 100 20
        \\of no height: 0 0 100 0, 0 0 100 0
    );
}

test "a stretched box follows every change of what it is in" {
    try helpers.onFreshThread(steps);
}

fn quirks() !void {
    try answers("stretchQuirks()",
        \\quirks: html 0 385, body 10 365, a 10 180, b 195 0, c 195 0, d 195 180
        \\standards: html 0 38, body 10 18, a 10 0, b 10 0, c 10 0, d 10 0
        \\body: html 0 200, body 10 180, a 10 180, b 195 0, c 195 0, d 195 180
        \\least: html 0 200, body 10 180, a 10 0, b 10 0, c 10 0, d 10 0
        \\phone: html 0 200, body 5 200, a 5 0, b 5 0, c 5 0, d 5 0
    );
}

test "what stretches in the body of a page in quirks mode fills the window, and a box without a height gives none" {
    try helpers.onFreshThread(quirks);
}

fn names() !void {
    try answers("stretchNames()",
        \\stretch: stretch stretch 1111
        \\STRETCH: stretch stretch 1111
        \\-webkit-fill-available: -webkit-fill-available stretch 1110
        \\-WebKit-Fill-Available: -webkit-fill-available stretch 1110
        \\-webkit-fit-content: -webkit-fit-content fit-content 1110
        \\-webkit-min-content: -webkit-min-content min-content 1110
        \\-webkit-max-content: -webkit-max-content max-content 1110
        \\-moz-available: no - 0000
        \\fill-available: no - 0000
    );
}

test "the names of stretch and of the contents' sizes with -webkit- are taken as they are written and computed to the ones without it" {
    try helpers.onFreshThread(names);
}
