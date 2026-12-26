//! What is absolutely positioned in an inline element that is positioned itself: a badge on a link, a tooltip on a word. Its containing block goes from
//! the corner where the element's first piece begins to the one where its last ends (CSS 2 10.1, point 4), and was the block around the element.
//!
//! The rows are in sel667_held.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn held() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_held.js"));
    const answer = try page.evaluate("held()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "an absolutely positioned box in a positioned inline element is placed and sized by that element, on one line and on two, and is hit there" {
    try helpers.onFreshThread(held);
}

fn moved() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // What moves the element, or makes it another, moves the box that it holds.
    try page.run(
        \\document.body.innerHTML = '<style>* { margin: 0 } #p { position: relative; width: 200px; font: 16px/20px Arial } #c { position: absolute; right: 0; top: 0; width: 10px; height: 10px }</style><p id=p><b id=before></b><span id=a style="position: relative">link<i id=c></i></span></p>';
        \\globalThis.where = () => { const all = a.getClientRects(), last = all[all.length - 1], r = c.getBoundingClientRect(); return [r.right - last.right, r.top - all[0].top].map((n) => Math.round(n * 100) / 100).join(); };
    );
    for ([_][2][]const u8{
        .{ "where()", "0,0" },
        .{ "before.textContent = 'one two '; where()", "0,0" },
        .{ "a.firstChild.data = 'a longer link'; where()", "0,0" },
        .{ "a.style.fontSize = '20px'; where()", "0,0" },
        .{ "p.style.width = '400px'; where()", "0,0" },
        .{ "a.style.position = 'static'; [p.getBoundingClientRect().right - c.getBoundingClientRect().right, c.getBoundingClientRect().top - p.getBoundingClientRect().top].join()", "0,0" },
        .{ "a.style.position = 'relative'; where()", "0,0" },
        .{ "c.style.width = '100%'; Math.round((c.getBoundingClientRect().width - a.getBoundingClientRect().width) * 100) / 100", "0" },
        .{ "getComputedStyle(c).left", "0px" },
    }) |case| {
        const source, const expected = case;
        errdefer std.debug.print("{s}\n", .{source});
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
}

test "a box that an inline element holds goes with it: another text before it, in it, another font, another width of the block" {
    try helpers.onFreshThread(moved);
}
