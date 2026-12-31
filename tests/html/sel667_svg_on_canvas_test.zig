//! An SVG picture that a page draws on a canvas is the drawing itself at the size that is asked for, with all that a page shows of it: its texts, what it uses twice, its masks and filters, its HTML
//! (HTML 4.12.5.1.15; GitHub #1798). It was the pixels of an image decoder, made larger.
//!
//! The rows are in sel667_svg_on_canvas.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn drawn() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_svg_on_canvas.js"));
    try page.run("var said = 'nothing'; run().then((text) => { said = text; }, (e) => { said = String(e); })");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\larger: true
        \\larger, by a scale: true
        \\a part of it, larger: rrr0
        \\smaller: -rr-0
        \\an ImageBitmap, larger: true
        \\an ImageBitmap of a part, larger: rr-0
        \\a letter: true
        \\an element that is used twice: rr-
        \\a style of its own: rb
        \\a clip: r-
        \\a mask: r-
        \\a filter: b-
        \\HTML in it: r-
        \\a picture in it: r-
        \\one that would have to be loaded: b
        \\a script in it: b
        \\an animation: b
        \\half through: 255,0,0,true
        \\an operator: -b
        \\a shadow: rb-
        \\a clip of the canvas: r-
        \\a pattern: rr-r
        \\the same again: rrrr-
        \\the pixels are the page's own: true
    , answer);
}

test "an SVG picture on a canvas is the drawing itself, at whatever size, with all that a page shows of it" {
    try helpers.onFreshThread(drawn);
}
