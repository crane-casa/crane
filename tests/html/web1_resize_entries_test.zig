//! The rectangle that a ResizeObserver gives of a box whose text goes down (GitHub #2501).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn expectNothing(page: helpers.Page) !void {
    try loop_settle.settle(page.browser);
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
    const left = try page.evaluate("String(left)");
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("0", left);
}

fn resized() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; globalThis.left = 1; document.body.innerHTML = '<div style="writing-mode: vertical-rl; width: 75px; height: 50px; padding: 1px 2px"></div><div style="writing-mode: vertical-lr; inline-size: 100px; block-size: 30px"></div><div style="width: 75px; height: 50px"></div>';
        \\const ro = new ResizeObserver((entries) => { left--; ro.disconnect(); const said = entries.map((e) => [e.contentRect.x, e.contentRect.y, e.contentRect.width, e.contentRect.height, e.contentBoxSize[0].inlineSize, e.contentBoxSize[0].blockSize].join()).join(' ');
        \\  if (said !== '2,1,75,50,50,75 0,0,30,100,100,30 0,0,75,50,75,50') wrong.push(said); }); for (const e of document.body.children) ro.observe(e);
    );
    try expectNothing(page);
}

test "the contentRect of a ResizeObserver is as wide as the box, in a vertical text too (GitHub #2501)" {
    try helpers.onFreshThread(resized);
}
