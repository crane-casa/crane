//! What a ResizeObserver says of a target that has a `zoom` (CSS Viewport 1, "The 'zoom' property": what a page is told of an element is in px of its own; Resize Observer 3.4.8): its content box, and
//! where that is in its padding box. The box of a shape in a drawing is in the drawing's own units, which no zoom changes.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn observe() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = [1, 2, 4].map((zoom) => `<div style="zoom: ${zoom}; width: 100px; height: 100px; border: 5px solid; padding: 5px 7px; box-sizing: border-box"></div>`).join('')
        \\  + '<svg style="zoom: 4" width="60" height="40"><g><rect width="50" height="30"/></g></svg>';
        \\globalThis.said = [];
        \\const all = new ResizeObserver((entries) => {
        \\  for (const { target, contentRect: c, contentBoxSize: [content], borderBoxSize: [border], devicePixelContentBoxSize: [pixels] } of entries)
        \\    said.push([target.localName, c.x, c.y, c.width, c.height, content.inlineSize, border.inlineSize, pixels.inlineSize / devicePixelRatio].join());
        \\});
        \\for (const one of document.querySelectorAll('div, svg, rect')) all.observe(one);
    );
    try page.settle();
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\div,7,5,76,80,76,100,76
        \\div,7,5,76,80,76,100,152
        \\div,7,5,76,80,76,100,304
        \\svg,0,0,60,40,60,60,240
        \\rect,0,0,50,30,50,50,200
    , said);
}

test "a target with a zoom is told in px of its own, where its content is too, and a shape in a drawing in the units of that" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(observe);
}
