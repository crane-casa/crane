//! The rectangles of a Range (GitHub #1145): the list was empty, whatever was in it.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux (wpt-results/lanes/str652/richtext-evidence/rangerects.txt),
//! which agree but where a row says so, for letters of 10 by 10 in lines of 20.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// rects(): of the range, from the corner of the block that its start is in, and then its bounding rectangle.
const markup =
    \\document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/20px Ahem } div, p { width: 300px }</style>';
    \\document.body.innerHTML = `<p id=one>one <b id=b>two</b> three</p><p id=wraps>aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj</p><p id=spaces>  one   two
    \\  three  </p><pre id=pre style="font: inherit">a
    \\
    \\  b
    \\</pre><div id=image>ab<img width=40 height=20 src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">cd<br>ef</div><div id=blocks><p id=p1>first</p><p id=p2>second <i>it</i></p></div>
    \\<div id=empty></div><div id=hidden style="display: none">hidden</div><p id=pad><span id=span style="padding: 5px; border: 1px solid">in it</span></p>
    \\<div id=contents><p>above</p><div style="display: contents"><div style="height: 30px">ab</div><div style="display: contents"><div style="height: 30px">cd</div></div></div><p>below</p></div>
    \\<div id=inline>ab<span style="display: contents">cd<b>ef</b></span>gh</div><div id=pair>a\u{1f320}b\u{1f320}</div><div id=mark>ae\u0301b</div><div id=host>in no slot</div><div id=slotted><b slot=x>one</b><i>two</i></div>
    \\<div id=out>ab<span style="position: absolute; left: 200px">abs</span><span style="position: relative; top: 5px">cd</span></div>`;
    \\globalThis.root = host.attachShadow({mode: 'open'}); root.innerHTML = '<div>the <b>tree</b></div>';
    \\slotted.attachShadow({mode: 'open'}).innerHTML = '<div style="height: 20px"><slot></slot></div><div style="height: 20px"><slot name=x></slot></div>';
    \\globalThis.rects = (block, a, ao, b, bo) => {
    \\  const r = document.createRange(); r.setStart(a, ao); r.setEnd(b, bo);
    \\  const o = block.getBoundingClientRect(), f = q => [q.x - o.x, q.y - o.y, q.width, q.height].join(), list = [...r.getClientRects()];
    \\  const all = r.getBoundingClientRect(); return list.length ? list.map(f).join(' ') + (list.length > 1 ? ' in ' + f(all) : f(all) === f(list[0]) ? '' : ' but ' + f(all)) : 'none' + (all.width || all.height || all.x || all.y ? ' but ' + f(all) : '');
    \\};
;

const rows = [_][2][]const u8{
    // Some letters, and a place between two of them.
    .{ "one, one.firstChild, 1, one.firstChild, 3", "10,5,20,10" },
    .{ "one, one.firstChild, 2, one.firstChild, 2", "20,5,0,10" },
    .{ "one, one.firstChild, 4, one.firstChild, 4", "40,5,0,10" },
    .{ "one, b.firstChild, 0, b.firstChild, 0", "40,5,0,10" },
    // An element that is selected, and the text in it.
    .{ "one, one.firstChild, 1, one.lastChild, 3", "10,5,30,10 40,5,30,10 40,5,30,10 70,5,30,10 in 10,5,90,10" },
    .{ "one, one, 0, one, 3", "0,5,40,10 40,5,30,10 40,5,30,10 70,5,60,10 in 0,5,130,10" },
    .{ "one, one, 1, one, 2", "40,5,30,10 40,5,30,10 in 40,5,30,10" },
    .{ "one, one, 1, one, 1", "none" },
    .{ "one, one, 3, one, 3", "none" },
    // Over the lines of a text, and at the space that a line wraps at (Chrome has a second one there, on the next line).
    .{ "wraps, wraps.firstChild, 5, wraps.firstChild, 40", "50,5,240,10 0,25,100,10 in 0,5,290,30" },
    .{ "wraps, wraps.firstChild, 29, wraps.firstChild, 30", "290,5,0,10" },
    .{ "wraps, wraps.firstChild, 29, wraps.firstChild, 29", "290,5,0,10" },
    // (Firefox: at the end of the line before.)
    .{ "wraps, wraps.firstChild, 30, wraps.firstChild, 30", "0,25,0,10" },
    // Spaces that collapse.
    .{ "spaces, spaces.firstChild, 0, spaces.firstChild, 2", "0,5,0,10" },
    .{ "spaces, spaces.firstChild, 5, spaces.firstChild, 8", "30,5,10,10" },
    .{ "spaces, spaces.firstChild, 6, spaces.firstChild, 6", "40,5,0,10" },
    .{ "spaces, spaces.firstChild, 0, spaces.firstChild, spaces.firstChild.length", "0,5,130,10" },
    .{ "spaces, spaces.firstChild, spaces.firstChild.length, spaces.firstChild, spaces.firstChild.length", "130,5,0,10" },
    // One for each line of a text that keeps its line breaks (Firefox; Chrome has one more at the end of each of them), and an empty
    // line has its own place (Chrome none, Firefox the end of the line before).
    .{ "pre, pre.firstChild, 0, pre.firstChild, pre.firstChild.length", "0,5,10,10 0,25,0,10 0,45,30,10 in 0,5,30,50" },
    .{ "pre, pre.firstChild, 2, pre.firstChild, 2", "0,25,0,10" },
    .{ "pre, pre.firstChild, 1, pre.firstChild, 2", "10,5,0,10" },
    // Images and line breaks.
    .{ "image, image, 1, image, 2", "20,0,40,20" },
    .{ "image, image, 1, image, 1", "none" },
    .{ "image, image.firstChild, 1, image.lastChild, 1", "10,12,10,10 20,0,40,20 60,12,20,10 80,12,0,10 0,32,10,10 in 0,0,80,42" },
    .{ "image, image, 3, image, 4", "80,12,0,10" },
    // Blocks.
    .{ "blocks, blocks, 0, blocks, 2", "0,0,300,20 0,5,50,10 0,20,300,20 0,25,70,10 70,25,20,10 in 0,0,300,40" },
    .{ "blocks, p1.firstChild, 2, p2.firstChild, 3", "20,5,30,10 0,25,30,10 in 0,5,50,30" },
    .{ "blocks, blocks, 0, p2.firstChild, 3", "0,0,300,20 0,5,50,10 0,25,30,10 in 0,0,300,35" },
    .{ "empty, empty, 0, empty, 0", "none" },
    .{ "one, hidden.firstChild, 0, hidden.firstChild, 3", "none" },
    .{ "pad, span.firstChild, 0, span.firstChild, 5", "6,5,50,10" },
    .{ "pad, pad, 0, pad, 1", "0,-1,62,22 6,5,50,10 in 0,-1,62,22" },
    // An element that has no box of its own is none of them: what is in it is selected (rangerects2.txt, and what is below).
    .{ "contents, contents, 1, contents, 2", "0,20,300,30 0,25,20,10 0,50,300,30 0,55,20,10 in 0,20,300,60" },
    .{ "contents, contents.firstChild.firstChild, 1, contents.lastChild.firstChild, 2", "10,5,40,10 0,20,300,30 0,25,20,10 0,50,300,30 0,55,20,10 0,85,20,10 in 0,5,300,90" },
    .{ "inline, inline, 1, inline, 2", "20,5,20,10 40,5,20,10 40,5,20,10 in 20,5,40,10" },
    // A letter of two code units, and one with a mark on it, is in the range or is not ("the full typographic character unit must
    // be included"), as in Chrome. Firefox leaves the letter out that the range ends in. Between its halves there is no place.
    .{ "pair, pair.firstChild, 2, pair.firstChild, 4", "10,5,20,10" },
    .{ "pair, pair.firstChild, 0, pair.firstChild, 2", "0,5,20,10" },
    .{ "pair, pair.firstChild, 2, pair.firstChild, 2", "10,5,0,10" },
    .{ "mark, mark.firstChild, 1, mark.firstChild, 2", "10,5,10,10" },
    .{ "mark, mark.firstChild, 2, mark.firstChild, 3", "10,5,10,10" },
    .{ "mark, mark.firstChild, 2, mark.firstChild, 4", "10,5,20,10" },
    .{ "mark, mark.firstChild, 1, mark.firstChild, 1", "10,5,0,10" },
    // A shadow tree has ranges of its own; what is in a slot is in the tree that it was written in.
    .{ "host, root, 0, root, 1", "0,0,300,20 0,5,40,10 40,5,40,10 in 0,0,300,20" },
    .{ "host, root.firstChild.firstChild, 1, root.firstChild.lastChild.firstChild, 2", "10,5,30,10 40,5,20,10 in 10,5,50,10" },
    .{ "host, host.firstChild, 0, host.firstChild, 3", "none" },
    .{ "slotted, slotted, 0, slotted, 2", "0,25,30,10 0,25,30,10 0,5,30,10 0,5,30,10 in 0,5,30,30" },
    // Boxes that are out of the flow, or moved in it.
    .{ "out, out, 0, out, 3", "0,5,20,10 200,0,30,20 200,5,30,10 20,10,20,10 20,10,20,10 in 0,0,230,20" },
};

fn rectangles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const question = try std.fmt.allocPrint(testing.allocator, "rects({s})", .{row[0]});
        defer testing.allocator.free(question);
        const got = try page.evaluate(question);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(row[1], got);
    }
    // Of a tree that is in no document.
    const got = try page.evaluate("(p => { p.textContent = 'text'; return rects(one, p.firstChild, 0, p.firstChild, 2); })(document.createElement('p'))");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("none", got);
    // And the caret at a point.
    const caret = try page.evaluate("(() => { const o = one.getBoundingClientRect(), r = document.caretRangeFromPoint(o.x + 21, o.y + 10).getBoundingClientRect(), p = document.caretPositionFromPoint(o.x + 21, o.y + 10).getClientRect(); return [r.x - o.x, r.width, r.height, p.x - o.x, p.width, p.height].join(); })()");
    defer testing.allocator.free(caret);
    try testing.expectEqualStrings("20,0,10,20,0,10", caret);
}

test "a Range has a rectangle for each line of the letters in it, and the boxes of the elements" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(rectangles);
}
