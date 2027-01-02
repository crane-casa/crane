//! A block in an inline element (CSS 2 9.2.1.1; GitHub #993): the lines before and after it, on which the inline element goes on, the
//! block between them, as wide as the block around the inline element, and margins that collapse as if the inline element were not
//! there. The values are Chrome 159's, Firefox 161's and Safari 27.3's, which agree on where each block and line is. Of the inline
//! element's own rectangles, each block's line is as wide as the container in Chrome and Safari, here too, and as the block in Firefox.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const deep_page = @import("sel667_deep_page.zig");

/// read(markup): `#t`, `#u` where there is one, and `#o`, the block of 200 px around it all; then the rectangles of `#s`: an empty
/// one, one of a block's line, or one on a line of text by its middle (its height is the font's).
const script =
    \\document.head.innerHTML = '<style>*{margin:0}body{font:10px/12px monospace}</style>';
    \\const f = v => Math.round(v * 100) / 100, all = r => [r.x, r.y, r.width, r.height].map(f).join(' ');
    \\const one = r => r.width == 0 && r.height == 0 ? 'none ' + f(r.x) + ' ' + f(r.y) : r.width > 40 ? 'block ' + all(r) : 'line ' + Math.ceil(r.y + r.height / 2 - 0.01);
    \\globalThis.read = markup => {
    \\  document.body.innerHTML = '<div id=o style="width:200px">' + markup + '</div>';
    \\  const box = id => { const e = document.getElementById(id); return e ? id + ' ' + all(e.getBoundingClientRect()) + ', ' : ''; };
    \\  return box('t') + box('u') + box('o') + [...document.getElementById('s').getClientRects()].map(one).join(', ');
    \\};
;

const cases = [_]struct { []const u8, []const u8 }{
    // No size of its own, and nothing around it in the way.
    .{ "<span id=s style='width:50px;height:20px'><div id=t>x</div></span>", "t 0 0 200 12, o 0 0 200 12, none 0 0, block 0 0 200 12, none 0 12" },
    .{ "<span id=s style='overflow:hidden;height:3px'><div id=t>x</div></span>", "t 0 0 200 12, o 0 0 200 12, none 0 0, block 0 0 200 12, none 0 12" },
    // An edge at the start makes a line before the block, one at the end a line after it; those above and below make none.
    .{ "<span id=s style='padding:0 10px'><div id=t>x</div></span>", "t 0 12 200 12, o 0 0 200 36, line 6, block 0 12 200 12, line 30" },
    .{ "<span id=s style='padding-left:10px'><div id=t>x</div></span>", "t 0 12 200 12, o 0 0 200 24, line 6, block 0 12 200 12, none 0 24" },
    .{ "<span id=s style='border-right:3px solid'><div id=t>x</div></span>", "t 0 0 200 12, o 0 0 200 24, none 0 0, block 0 0 200 12, line 18" },
    .{ "<span id=s style='padding:10px 0;border-top:3px solid'><div id=t>x</div></span>", "t 0 0 200 12, o 0 0 200 12, none 0 0, block 0 0 200 12, none 0 12" },
    .{ "<span id=s><b style='padding-left:7px'><div id=t>x</div></b></span>", "t 0 12 200 12, o 0 0 200 24, line 6, block 0 12 200 12, none 0 24" },
    // What stands beside it goes on the same lines.
    .{ "a<span id=s>b<div id=t>x</div>c</span>d", "t 0 12 200 12, o 0 0 200 36, line 6, block 0 12 200 12, line 30" },
    .{ "a <span id=s> b <div id=t>x</div> c </span> d", "t 0 12 200 12, o 0 0 200 36, line 6, block 0 12 200 12, line 30" },
    .{ "<span id=s>a<b>b<div>c<span>d<div id=t>x</div>e</span>f</div>g</b>h</span>", "t 0 24 200 12, o 0 0 200 60, line 6, block 0 12 200 36, line 54" },
    .{ "<span id=s>a<br><div id=t>x</div><br>b</span>", "t 0 12 200 12, o 0 0 200 48, line 6, block 0 12 200 12, line 30, line 42" },
    .{ "<div style='text-align:right'><span id=s><div id=t style='width:50px'>x</div></span></div>", "t 0 0 50 12, o 0 0 200 12, none 200 0, block 0 0 200 12, none 200 12" },
    .{ "<span id=s style='line-height:30px'>a<div id=t>x</div>b</span>", "t 0 30 200 30, o 0 0 200 90, line 15, block 0 30 200 30, line 75" },
    // Its margins collapse with those of the block around the inline element, with its neighbours' there, and not through a line.
    .{ "<span id=s><div id=t style='margin:10px 20px'>x</div></span>", "t 20 10 160 12, o 0 10 200 12, none 0 10, block 0 10 200 12, none 0 32" },
    .{ "<p>p</p><span id=s><div id=t style='margin:10px'>x</div></span><p>q</p>", "t 10 22 180 12, o 0 0 200 56, none 0 22, block 0 22 200 12, none 0 44" },
    .{ "<p id=u style='margin:7px 0'>p</p><span id=s> <div id=t style='margin:5px 0'>x</div> </span><p style='margin:3px 0'>q</p>", "t 0 26 200 12, u 0 7 200 12, o 0 7 200 48, none 0 26, block 0 26 200 12, none 0 43" },
    .{ "<span id=s><div id=t style='margin:10px 0'>x</div><div id=u style='margin:15px 0'>y</div></span>", "t 0 10 200 12, u 0 37 200 12, o 0 10 200 39, none 0 10, block 0 10 200 12, block 0 37 200 12, none 0 64" },
    .{ "<span id=s><div id=t style='margin:10px 0'>x</div>mid<div id=u style='margin:15px 0'>y</div></span>", "t 0 10 200 12, u 0 59 200 12, o 0 10 200 61, none 0 10, block 0 10 200 12, line 38, block 0 59 200 12, none 0 86" },
    .{ "a<span id=s><div id=t style='margin:10px 0'>x</div></span>b", "t 0 22 200 12, o 0 0 200 56, line 6, block 0 22 200 12, line 50" },
    .{ "a<span id=s><div id=t style='margin:10px 0'></div></span>b", "t 0 22 200 0, o 0 0 200 34, line 6, block 0 22 200 0, line 28" },
    .{ "<span id=s><div id=t style='margin:10px 0'></div></span>", "t 0 10 200 0, o 0 10 200 0, none 0 10, block 0 10 200 0, none 0 10" },
    .{ "<span id=s><div id=t style='width:50px;margin:0 auto'>x</div></span>", "t 75 0 50 12, o 0 0 200 12, none 0 0, block 0 0 200 12, none 0 12" },
    // Percentages are of the block around, and the inline element moves what is in it.
    .{ "<div style='height:100px'><span id=s><div id=t style='width:50%;height:50%'></div></span></div>", "t 0 0 100 50, o 0 0 200 100, none 0 0, block 0 0 200 50, none 0 50" },
    .{ "<span id=s style='position:relative;left:5px;top:7px'>a<div id=t>x</div></span>", "t 5 19 200 12, o 0 0 200 24, line 13, block 5 19 200 12, none 5 31" },
    // Floats before it, in it and after it.
    .{ "<span id=s><b id=u style='float:left;width:30px;height:20px'></b><div id=t>x</div></span>", "t 0 0 200 12, u 0 0 30 20, o 0 0 200 12, none 30 0, block 0 0 200 12, none 30 12" },
    .{ "<b id=u style='float:left;width:30px;height:20px'></b><span id=s><div id=t style='overflow:hidden'>x</div></span>", "t 30 0 170 12, u 0 0 30 20, o 0 0 200 12, none 30 0, block 0 0 200 12, none 30 12" },
    .{ "<b id=u style='float:left;width:30px;height:20px'></b><span id=s>a<div id=t style='clear:left'>x</div></span>", "t 0 20 200 12, u 0 0 30 20, o 0 0 200 32, line 6, block 0 20 200 12, none 0 32" },
    .{ "<span id=s><div id=t>x</div><b id=u style='float:left;width:30px;height:20px'></b></span>", "t 0 0 200 12, u 0 12 30 20, o 0 0 200 12, none 0 0, block 0 0 200 12, none 30 12" },
    // Positioned ones in it, by the inline element's flow.
    .{ "<span id=s><div style='margin-bottom:10px'>x</div><b id=t style='position:absolute;width:3px;height:3px'></b><div>y</div></span>", "t 0 22 3 3, o 0 0 200 34, none 0 0, block 0 0 200 12, none 0 22, block 0 22 200 12, none 0 34" },
    // Other kinds of blocks.
    .{ "<span id=s>a<hr id=t>b</span>", "t 0 12 200 2, o 0 0 200 26, line 6, block 0 12 200 2, line 20" },
    .{ "<span id=s>a<div id=t style='display:flex'><b style='width:10px;height:10px'></b></div>b</span>", "t 0 12 200 10, o 0 0 200 34, line 6, block 0 12 200 10, line 28" },
    .{ "<span id=s>a<table id=t style='border-spacing:0;width:90px'><tr><td style='padding:0'>x</table>b</span>", "t 0 12 90 12, o 0 0 200 36, line 6, block 0 12 200 12, line 30" },
    // A width from the contents is the widest line's or block's.
    .{ "<div id=u style='float:left'>a<span id=s>b<div id=t style='width:70px;margin:0 5px'></div></span></div>", "t 5 12 70 0, u 0 0 80 12, o 0 0 200 0, line 6, block 0 12 80 0, none 0 12" },
};

fn blocks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "read(`{s}`)", .{case[0]});
        defer testing.allocator.free(source);
        const value = try page.evaluate(source);
        defer testing.allocator.free(value);
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case[0], case[1] });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case[0], value });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "a block in an inline element is laid out as if the inline element were around it nowhere, between the lines before and after it" {
    try helpers.onFreshThread(blocks);
}

fn offsets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Where the first line has it, and as wide as all of them: a line and a block, and two lines of another block.
    const got = try page.evaluate(
        \\document.head.innerHTML = '<style>*{margin:0}body{font:10px/12px monospace}i{display:inline-block;height:5px;width:20px}</style>';
        \\['<i></i><span id=s><i></i><div>x</div></span>', '<div style="width:50px"><i></i><span id=s><i></i><i></i></span></div>'].map(markup => {
        \\  document.body.innerHTML = '<div style="width:200px;margin-left:7px">' + markup + '</div>';
        \\  const s = document.getElementById('s'); return [s.offsetLeft, s.offsetWidth].join(' ');
        \\}).join()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("27 200,27 40", got);
    // Beside a block that is less wide than its line, the inline element is what is there.
    const hit = try page.evaluate(
        \\document.body.innerHTML = '<div id=o style="width:200px"><span id=s><div id=t style="width:50px;height:20px"></div></span></div>';
        \\[20, 100].map(x => document.elementsFromPoint(x, 10).map(e => e.id || e.localName).join('>')).join()
    );
    defer testing.allocator.free(hit);
    try testing.expectEqualStrings("t>s>o>body>html,s>o>body>html", hit);
}

test "an inline element's offsetLeft is its first line's, and a block's line in it is hit as it" {
    try helpers.onFreshThread(offsets);
}

fn changes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    // What changes is laid out again: the inline element's edges, the block's margins, what is before and after it, and the block itself.
    // (Safari's; Chrome 159 makes no line when an edge comes to an element that is there, though it does when it is there first.)
    const got = try page.evaluate(
        \\read('a<span id=s><div id=t>x</div></span>');
        \\const said = [], say = () => said.push([...document.querySelectorAll('#t, #u')].map(e => e.getBoundingClientRect()).map(r => r.y + '+' + r.height).join(' ') + ' of ' + o.getBoundingClientRect().height);
        \\say(); o.firstChild.data = ''; say(); s.style.paddingLeft = '4px'; say(); t.style.marginTop = '5px'; say(); s.style.paddingLeft = ''; say();
        \\s.append('b'); say(); t.style.height = '20px'; say(); s.insertAdjacentHTML('beforeend', '<div id=u>u</div>'); say(); t.style.display = 'none'; say();
        \\t.style.display = ''; say(); t.remove(); say(); u.remove(); say(); said.join('; ')
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("12+12 of 24; 0+12 of 12; 12+12 of 24; 17+12 of 29; 5+12 of 12; 5+12 of 24; 5+20 of 32; 5+20 37+12 of 44; 0+0 12+12 of 24; 5+20 37+12 of 44; 12+12 of 24;  of 12", got);
}

test "a change in an inline element with a block, or of either, is laid out again" {
    try helpers.onFreshThread(changes);
}

test "blocks and inline elements in one another, 16,384 deep, are laid out to the depth that a box can have (GitHub #830)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try deep_page.runOnMainStack(
        \\LEVELS = 16384;
        \\const b = deep(document.body, () => { const s = document.createElement('span'); s.append(document.createElement('div')); return s; });
        \\b.append('text');
        \\equal(b.getClientRects().length, 0);
        \\const first = document.body.firstChild;
        \\equal([first.localName, first.firstChild.localName, first.firstChild.offsetWidth], ['span', 'div', document.body.offsetWidth]);
    );
}
