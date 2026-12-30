//! The zoom of an element is "the product of its computed value of zoom and all flat tree ancestors' computed values of zoom" (CSS Viewport 1 4), and has an end at both sides, as each number has that a
//! box is counted with (CSS Values 4 5): a millionth and a million, where Chrome 159 and Safari 27.3 have them too.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn look() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a><div id=b style="border: 3px solid; height: 50px; width: 10px"></div></div>';
        \\globalThis.said = [];
        \\for (const [outer, inner] of [['calc(infinity)', '1'], ['calc(infinity)', 'calc(infinity)'], ['1e300', '1e300'], ['1e7', '1'], ['1e6', '1'], ['1e5', '1e5'], ['1000', '100'], ['1e-3', '1e-3'], ['1e-5', '1e-5'], ['1e-300', '1e-300'], ['0.01', '0.5']]) {
        \\  a.style.zoom = outer;
        \\  b.style.zoom = inner;
        \\  said.push([outer, inner, b.currentCSSZoom, Number.isFinite(b.getBoundingClientRect().height)].join(' '));
        \\}
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\calc(infinity) 1 1000000 true
        \\calc(infinity) calc(infinity) 1000000 true
        \\1e300 1e300 1000000 true
        \\1e7 1 1000000 true
        \\1e6 1 1000000 true
        \\1e5 1e5 1000000 true
        \\1000 100 100000 true
        \\1e-3 1e-3 0.000001 true
        \\1e-5 1e-5 0.000001 true
        \\1e-300 1e-300 0.000001 true
        \\0.01 0.5 0.005 true
    , said);
    // Each length of a box that is so large is one that a column can end in.
    try page.run(
        \\const lengths = ['border: 3px solid', 'columns: 3px; column-rule: 1px solid', 'columns: 2; column-height: 9px', 'display: table; border-spacing: 3px', 'contain: size; contain-intrinsic-size: 5px', 'tab-size: 3px; white-space: pre', 'overflow: clip; overflow-clip-margin: 3px'];
        \\document.body.innerHTML = lengths.map((one) => `<div style="columns: 2; height: 100px"><div style="zoom: calc(infinity); height: 50px; ${one}"><div style="display: flex; zoom: calc(infinity); ${one}">1\t2</div></div></div>`).join('');
        \\globalThis.all = [...document.querySelectorAll('div')].every((one) => Number.isFinite(one.getBoundingClientRect().height) && Number.isFinite(one.getBoundingClientRect().x));
    );
    const all = try page.evaluate("String(all)");
    defer testing.allocator.free(all);
    try testing.expectEqualStrings("true", all);
}

test "a zoom has an end at both sides, and what is zoomed is finite" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(look);
}
