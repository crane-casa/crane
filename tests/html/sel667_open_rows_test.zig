//! What is folded opens: a transition of `grid-template-rows` from `0fr` to `1fr` runs, and a quarter of the way the row is a quarter as high (CSS Grid 2 7.2.5; CSS Transitions 1 3), as in Chrome 160,
//! Firefox 162 and Safari 27.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn opens() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=d style="display: grid; width: 100px; height: 100px; grid-template-rows: 0fr; transition: grid-template-rows 1s linear"><p id=p style="margin: 0; min-height: 0; overflow: hidden"></p></div>';
        \\globalThis.said = [getComputedStyle(d).gridTemplateRows];
        \\d.style.gridTemplateRows = '1fr';
        \\said.push(getComputedStyle(d).gridTemplateRows);
        \\const running = d.getAnimations();
        \\said.push(running.length);
        \\for (const one of running) { one.pause(); for (const at of [250, 750]) { one.currentTime = at; said.push(p.offsetHeight); } one.finish(); }
        \\said.push(p.offsetHeight);
    );
    const said = try page.evaluate("said.join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("0px 0px 1 25 75 100", said);
}

test "a row goes from 0fr to 1fr in a transition" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(opens);
}
