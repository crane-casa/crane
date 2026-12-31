//! An SVG picture that a page draws on a canvas is the drawing itself at the size that is asked for, with all that a page shows of it: its texts, what it uses twice, its masks and filters, its HTML
//! (HTML 4.12.5.1.15; GitHub #1798). It was the pixels of an image decoder, made larger.
//!
//! The rows are in sel667_svg_on_canvas.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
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

fn kept() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const memory = &runtime.BrowserScope.ofInstance(document).dom_memory;
    try page.run(
        \\var own = new Image(), g = document.createElement('canvas').getContext('2d');
        \\own.src = 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect width="12" height="12" fill="red"/><text y="20">abc</text></svg>';
        \\var draw = () => { g.drawImage(own, 0, 0, 100, 100); return g.getImageData(10, 10, 1, 1).data.join(); };
        \\document.body.append(own);
        \\draw();
    );
    try page.settle();
    const before = memory.live;
    try page.run("if (draw() !== '255,0,0,255') throw 1");
    const with = memory.live;
    try testing.expect(with > before);
    // It is kept once, whatever the sizes are, and none of those.
    try page.run("for (let i = 0; i < 50; i++) { g.drawImage(own, 0, 0, 100 + i, 90 + i); draw(); }");
    try testing.expectEqual(with, memory.live);
    // And as long as somebody has the image: here that is this test in the end, and then nobody.
    const element = try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("img")) orelse return error.NoElement;
    const image = dom.image_sources.imageUsability(element, .srgb, .later).good.later.?.image.retain();
    try testing.expect(image.drawing != null);
    try page.run("own.removeAttribute('src')");
    try page.settle();
    try testing.expectEqual(1, image.refs);
    const told = image.ofOneHolder();
    try testing.expect(told >= image.drawing.?.bytes());
    const last = memory.live;
    image.release();
    try testing.expectEqual(last - told, memory.live);
}

test "the drawing of an SVG picture is kept once, is told to the engine, and goes with the image" {
    try helpers.onFreshThread(kept);
}
