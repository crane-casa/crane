//! A shape whose place or size is a calculation is where that puts it: `min()`, `max()` and `clamp()` are worked out for the size that a
//! percentage in them is of, as the layout works them out for a box (GitHub #1096, #1047). Chrome 160 and Firefox 162 say the same.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn calculations() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 8px } svg { display: block }</style>';
        \\document.body.innerHTML = '<svg id=s width=200 height=100 style="font-size: 10px"><circle id=c style="r: calc(10px + 10%); cx: 60px; cy: 40px" />' +
        \\  '<rect id=r style="width: min(50%, 30px); height: 20px; x: calc(1em + 2px); y: 70px" /><rect id=m style="x: max(60%, 10px); y: clamp(10px, 5%, 50px); width: max(10%, 5px); height: calc(5% * 2)" /></svg>';
        \\const round = v => Math.round(v * 100) / 100, box = id => { const b = document.getElementById(id).getBBox(); return [b.x, b.y, b.width, b.height].map(round).join(' '); };
        \\globalThis.boxes = ['c', 'r', 'm'].map(box).join('; ');
        \\// Within each and beyond it: a percentage of the radius is of the diagonal (SVG 2 8.9).
        \\globalThis.points = [[93, 48], [95, 48], [49, 83], [51, 83], [147, 23], [149, 23]].map(([x, y]) => document.elementFromPoint(x, y).id).join(' ');
    );
    const said = try page.evaluate("boxes + ' | ' + points");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("34.19 14.19 51.62 51.62; 12 70 30 20; 120 10 20 10 | c s r s m s", said);
}

test "a calculation places and sizes a shape (GitHub #1096, #1047)" {
    try helpers.onFreshThread(calculations);
}
