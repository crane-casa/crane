//! What is between two places or two sizes of anchors, in a transition and in an animation (GitHub #2407; CSS Anchor Positioning 1 3.2, 5.1: both are lengths as computed). Crane was at
//! the end at once: a length of which the layout is asked for a part could not be mixed with another one.
//!
//! Each transition is in the middle from its first moment on, and stays there for a long time. The places are Chrome 160's and Firefox 162's (WPT css/css-anchor-position/
//! anchor-transition-001.html and its like).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(wanted, said);
}

fn between() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\globalThis.put = (from, to, more) => {
        \\  document.body.innerHTML = `<style>#a { anchor-name: --a; width: 200px; height: 100px } #b { anchor-name: --b; margin: 100px 0 0 400px; width: 100px; height: 200px } #x { position: absolute; width: 30px; height: 10px; transition: all 100000s -50000s linear; ${from} } #x.on { ${to} }</style><div id=a></div><div id=b></div><div id=x></div>` + (more || '');
        \\  x.getBoundingClientRect(); x.className = 'on';
        \\};
        \\globalThis.at = () => { const r = x.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].map(n => Math.round(n)).join(); };
    );
    for ([_][4][]const u8{
        .{ "left: anchor(--a right); top: anchor(--a top)", "left: anchor(--b left); top: anchor(--b bottom)", "", "300,200,30,10" },
        .{ "left: 0; top: 0; width: anchor-size(--a width); height: anchor-size(--a height)", "width: anchor-size(--b width); height: anchor-size(--b height)", "", "0,0,150,150" },
        .{ "left: 100px; top: 10%", "left: calc(anchor(--a right) + 20px); top: anchor(--a bottom)", "", "160,88,30,10" },
        .{ "position-anchor: --a; left: anchor(left); top: anchor(25%)", "left: anchor(right); top: anchor(bottom)", "", "100,63,30,10" },
        // One that there is not has what is said instead, and without that the whole length is none.
        .{ "left: 10px; top: 0", "left: anchor(--c left, 50px)", "", "30,0,30,10" },
    }) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "put('{s}', '{s}', '{s}'); at()", .{ row[0], row[1], row[2] });
        defer testing.allocator.free(ask);
        try expect(page, ask, row[3]);
    }
    // It goes with its anchors.
    try expect(page, "put('left: anchor(--a right); top: 0', 'left: anchor(--b left)'); at()", "300,0,30,10");
    try expect(page, "b.style.marginLeft = '600px'; at()", "400,0,30,10");
    try expect(page, "a.style.anchorName = 'none'; b.style.anchorName = '--b, --a'; at()", "650,0,30,10");
    // An animation, and one that is added to what the style says.
    try expect(page, "put('left: 0; top: 0; transition: none', ''); x.animate({ left: ['anchor(--a right)', 'anchor(--b left)'] }, { duration: 1e6, delay: -5e5 }).pause(); at()", "300,0,30,10");
    try expect(page, "put('left: anchor(--a right); top: 0; transition: none', ''); x.animate({ left: ['10px', '30px'], composite: 'add' }, { duration: 1e6, delay: -5e5 }).pause(); at()", "220,0,30,10");
    // The names of a shadow tree are its own, in the mix too.
    try page.run(
        \\document.body.innerHTML = '<div id=a style="anchor-name: --a; width: 50px; height: 20px"></div><div id=h></div>';
        \\h.attachShadow({ mode: 'open' }).innerHTML = '<style>#a { anchor-name: --a; width: 300px; height: 30px } #x { position: absolute; top: 0; width: 30px; height: 10px; left: 0; transition: left 100000s -50000s linear } #x.on { left: anchor(--a right) }</style><div id=a></div><div id=x></div>';
        \\globalThis.x = h.shadowRoot.getElementById('x'); x.getBoundingClientRect(); x.className = 'on';
    );
    try expect(page, "at()", "150,0,30,10");
}

test "between two anchors a transition and an animation are between them" {
    try helpers.onFreshThread(between);
}
