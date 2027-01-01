//! `font-size: math` (CSS Fonts 4 2.5; GitHub #2478), which `font` has too: as large as the parent's font where no formula is deeper than another. Of a canvas it is the element's own size, and `medium`
//! in a document without a window. It was no size, so that a canvas kept the font that it had.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<div style="font: 30px serif"><p style="font-size: math">a<code style="font-size: math">b</code></p><canvas></canvas></div>';
        \\  const [p, code] = [...document.querySelectorAll('p, code')].map((e) => getComputedStyle(e).fontSize);
        \\  const of = (canvas, font) => { const context = canvas.getContext('2d'); context.font = '7px serif'; context.font = font; return context.font; };
        \\  const bare = () => new Document().createElementNS('http://www.w3.org/1999/xhtml', 'canvas');
        \\  return [CSS.supports('font-size', 'math'), p, code, document.querySelector('p').style.fontSize,
        \\    of(document.querySelector('canvas'), 'math serif'), of(document.querySelector('canvas'), 'italic math serif'), of(document.createElement('canvas'), 'math serif'),
        \\    of(bare(), 'math serif'), of(bare(), '2em serif'), of(new OffscreenCanvas(1, 1), 'math serif')].join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    // As in Chrome 160, Firefox 162 and Safari 27.3, but for what these differ in: `math` in the last three.
    try testing.expectEqualStrings("true\n30px\n30px\nmath\n30px serif\nitalic 30px serif\n10px serif\n16px serif\n20px serif\n16px serif", said);
}

test "font-size: math is as large as the font around it" {
    try helpers.onFreshThread(sizes);
}
