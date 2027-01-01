//! `FillPaint` and `StrokePaint` as the input of a filter's primitive are what the context of a canvas fills and strokes with, everywhere (Filter Effects 1 9.2; GitHub
//! #2477). They were names that nothing has. And a map that nobody may read displaces nothing (9.9): a canvas that somebody else's picture was drawn on had its own pixels moved by that.
//!
//! The rows are in sel667_filter_paints.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

/// On a canvas as in Chrome 160, which has a gradient where the context's matrix does not put it, and in Firefox 162, which has a pattern across alone in every row. Of an element they are
/// names that nothing has, as in Chrome and in Safari 27.3, and not its paints as in Firefox: WPT css/filter-effects/filter-subregion-01 has them so (docs/deviations.md).
fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_filter_paints.js"));
    try page.run("var said = 'nothing'; paints().then((text) => { said = text; }, (e) => { said = String(e); })");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\fill, a colour: 0,159,0,128 0,159,0,128 0,159,0,128
        \\fill, a pattern: 0,0,0,0 170,0,170,255 170,0,170,255
        \\fill, across alone: 0,0,0,0 0,0,0,0 0,0,0,0
        \\fill, half of one: 0,0,0,0 0,0,0,0 0,0,255,102
        \\fill, a gradient: 0,255,0,255 255,0,0,255 255,0,0,255
        \\stroke, a colour: 0,0,170,255 0,0,170,255 0,0,170,255
        \\stroke, a pattern: 0,0,170,255 0,0,170,255 0,0,170,255
        \\stroke, across alone: 0,0,170,255 0,0,170,255 0,0,170,255
        \\stroke, half of one: 0,0,170,255 0,0,170,255 0,0,170,255
        \\stroke, a gradient: 0,0,170,255 0,0,170,255 0,0,170,255
        \\other, a colour: 0,0,0,0 0,0,170,255 0,0,0,0
        \\other, a pattern: 0,0,0,0 0,0,170,255 0,0,0,0
        \\other, across alone: 0,0,0,0 0,0,170,255 0,0,0,0
        \\other, half of one: 0,0,0,0 0,0,170,255 0,0,0,0
        \\other, a gradient: 0,0,0,0 0,0,170,255 0,0,0,0
        \\moved: 255,0,0,255 0,255,0,255
        \\fill of an element, fill="#0a0" fill-opacity=".5": 0,169,0,128 0,0,170,255 0,0,0,0 0,0,0,0
        \\fill of an element, fill="url(#g)": 0,255,0,255 0,0,170,255 0,0,0,0 0,0,0,0
        \\fill of an element, fill="none": 0,0,0,0 0,0,170,255 0,0,0,0 0,0,0,0
        \\stroke of an element, fill="#0a0" fill-opacity=".5": 255,255,255,255 255,255,255,255 255,255,255,255 0,0,0,0
        \\stroke of an element, fill="url(#g)": 255,255,255,255 255,255,255,255 255,255,255,255 0,0,0,0
        \\stroke of an element, fill="none": 255,255,255,255 255,255,255,255 255,255,255,255 0,0,0,0
        \\other of an element, fill="#0a0" fill-opacity=".5": 0,169,0,128 0,0,170,255 0,0,0,0 0,0,0,0
        \\other of an element, fill="url(#g)": 0,255,0,255 0,0,170,255 0,0,0,0 0,0,0,0
        \\other of an element, fill="none": 0,0,0,0 0,0,170,255 0,0,0,0 0,0,0,0
    , answer);
}

test "FillPaint and StrokePaint are what the context of a canvas fills and strokes with, in its filter" {
    try helpers.onFreshThread(rows);
}

/// WPT html/canvas/element/manual/filters/svg-displacement-filter-tainted-sourcealpha and -fillpaint, where a picture of another origin makes the canvas so. Here the colour of a text does.
fn unread() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    for ([_][]const u8{ "SourceAlpha", "FillPaint", "StrokePaint" }) |map| for ([_]bool{ false, true }) |is_tainted| {
        errdefer std.debug.print("{s}, {s}\n", .{ map, if (is_tainted) "of a canvas that nobody may read" else "of any other" });
        var buffer: [1200]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer,
            \\document.body.innerHTML = `<canvas width=40 height=40></canvas><svg width="0" height="0"><filter id="text"><feFlood flood-color="currentcolor"/></filter>
            \\  <filter id="by" x="0" y="0" width="1" height="1" color-interpolation-filters="sRGB"><feDisplacementMap in="SourceGraphic" in2="{s}" scale="40" xChannelSelector="A" yChannelSelector="A"/></filter></svg>`;
            \\(() => {{
            \\  const context = document.querySelector('canvas').getContext('2d');
            \\  if ({}) {{ context.filter = 'url(#text)'; context.fillRect(0, 0, 40, 40); context.filter = 'none'; }}
            \\  context.fillStyle = context.strokeStyle = '#f00'; context.fillRect(0, 0, 40, 40);
            \\  context.fillStyle = context.strokeStyle = '#0f0'; context.filter = 'url(#by)'; context.fillRect(0, 0, 40, 40);
            \\}})();
        , .{ map, is_tainted }));
        const element = try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("canvas")) orelse return error.NoElement;
        const source = dom.image_sources.canvasUsability(element).good;
        try testing.expectEqual(!is_tainted, source.origin_clean);
        // (20 px from the right and below come to this place, which are none there: it is red still.)
        const at = source.pixels[(30 * 40 + 30) * 4 ..][0..4];
        try testing.expectEqualSlices(u8, if (is_tainted) &.{ 0, 255, 0, 255 } else &.{ 255, 0, 0, 255 }, at);
    };
}

test "a canvas that nobody may read moves nothing by a displacement map" {
    try helpers.onFreshThread(unread);
}
