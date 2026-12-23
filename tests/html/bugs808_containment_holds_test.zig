//! A box with layout or paint containment holds its contents in (CSS Contain 2 3.3, 3.4; GitHub #959): it is the containing block of
//! the absolutely and the fixed positioned boxes in it, a formatting context and a stacking context of its own; with layout
//! containment what overflows it scrolls nothing, and it has no baseline. Every value is that of Chrome 159, Firefox 161 and Safari
//! 27.3, which agree in each, but for the baseline of `overflow: clip`, which is that of the first two.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, expected: []const u8, source: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: '*{margin:0}' }));
        \\globalThis.show = (style, inner) => {
        \\  const c = document.createElement('div');
        \\  c.id = 'outer'; c.style = style; c.innerHTML = inner;
        \\  document.body.prepend(c);
        \\  return c;
        \\};
    );
    return page;
}

fn positionedBoxesAreHeld() !void {
    const page = try open();
    defer page.close();
    // Each child's offsetParent, its offset there, and its place in the box around the contained one.
    try page.run(
        \\globalThis.placed = style => [['', ''], ['position:absolute;left:5px;top:6px', ''], ['position:absolute', ''], ['position:absolute;left:5px;top:6px', 'position:relative;left:3px'],
        \\  ['position:fixed;left:5px;top:6px', ''], ['position:fixed;right:5px;bottom:6px', 'position:relative;left:3px']].map(([child, around]) => {
        \\  const c = show('position:relative;width:400px;height:300px;margin-left:20px', '<div id=box style="margin:7px 0 0 30px;width:200px;height:100px;' + style + '"><section style="' + around + '"><p id=p style="' + child + ';width:5px;height:5px"></p></section></div>');
        \\  const p = c.querySelector('#p'), r = p.getBoundingClientRect(), o = c.getBoundingClientRect(), on = p.offsetParent;
        \\  const said = (on ? on.id || on.localName : null) + ' ' + p.offsetLeft + ',' + p.offsetTop + ' at ' + (r.x - o.x) + ',' + (r.y - o.y);
        \\  c.remove();
        \\  return said;
        \\}).join('\n');
    );
    try expect(page,
        \\outer 30,0 at 30,0
        \\outer 5,6 at 5,6
        \\outer 30,0 at 30,0
        \\section 5,6 at 38,6
        \\null 5,6 at -15,-1
    , "placed('contain:style size').split('\\n').slice(0, 5).join('\\n')");
    const held =
        \\box 0,0 at 30,0
        \\box 5,6 at 35,6
        \\box 0,0 at 30,0
        \\section 5,6 at 38,6
        \\box 5,6 at 35,6
        \\box 190,89 at 220,89
    ;
    try expect(page, held, "placed('contain:paint')");
    try expect(page, held, "placed('contain:layout')");
    try expect(page, held, "placed('content-visibility:auto')");
    try expect(page, "box 198,97 at 230,99", "placed('contain:content;padding:4px;border:2px solid').split('\\n')[5]");
    // When containment comes and goes, what is in the box is placed anew.
    try expect(page, "35,6 5,6 35,6",
        \\(() => {
        \\  const c = show('position:relative;width:400px;height:300px', '<div id=box style="margin:7px 0 0 30px;width:200px;height:100px"><p id=p style="position:absolute;left:5px;top:6px;width:5px;height:5px"></p></div>');
        \\  const said = ['paint', 'none', 'layout'].map(value => {
        \\    c.querySelector('#box').style.contain = value;
        \\    const r = c.querySelector('#p').getBoundingClientRect(), o = c.getBoundingClientRect();
        \\    return (r.x - o.x) + ',' + (r.y - o.y);
        \\  });
        \\  c.remove();
        \\  return said.join(' ');
        \\})()
    );
}

test "a box with layout or paint containment is the containing block and the offsetParent of the positioned boxes in it, fixed ones too" {
    try helpers.onFreshThread(positionedBoxesAreHeld);
}

fn heldFixedBoxScrolls() !void {
    const page = try open();
    defer page.close();
    try page.run(
        \\globalThis.scrolled = (style, child) => {
        \\  const f = document.createElement('iframe');
        \\  f.style = 'width:200px;height:150px;border:0';
        \\  document.body.append(f);
        \\  const d = f.contentDocument, w = f.contentWindow;
        \\  d.open(); d.write('<!doctype html><style>*{margin:0}</style><div style="width:50px;height:50px;' + style + '"><p style="position:fixed;left:300px;top:10px;width:10px;height:10px;' + child + '"></p></div><div style="height:900px"></div>'); d.close();
        \\  const p = d.querySelector('p'), said = [p.getBoundingClientRect().y];
        \\  w.scrollTo(0, 100); said.push(p.getBoundingClientRect().y);
        \\  p.scrollIntoView(); said.push(w.scrollY);
        \\  said.push(d.documentElement.scrollWidth);
        \\  f.remove();
        \\  return said.join(' ');
        \\};
    );
    try expect(page, "10 10 100 200", "scrolled('', '')");
    try expect(page, "10 -90 10 200", "scrolled('contain:layout', '')");
    try expect(page, "10 -90 10 200", "scrolled('contain:paint', '')");
    try expect(page, "10 -90 10 200", "scrolled('contain:layout;position:relative', '')");
}

test "a fixed box that a contained box holds scrolls with the page, and comes into view" {
    try helpers.onFreshThread(heldFixedBoxScrolls);
}

fn contentsStayIn() !void {
    const page = try open();
    defer page.close();
    const values = "['', 'overflow:clip', 'contain:style', 'contain:paint', 'contain:layout', 'content-visibility:auto']";
    // The margins of its children.
    try expect(page, "5 5 5 25 25", "['', 'overflow:clip', 'contain:style', 'contain:paint', 'contain:layout'].map(s => { const c = show('width:400px', '<div style=\"' + s + '\"><p style=\"margin:10px 0;height:5px\"></p></div>'), h = c.firstChild.getBoundingClientRect().height; c.remove(); return h }).join(' ')");
    // The floats beside it, and those in it.
    try expect(page, "0 200x10, 0 200x10, 0 200x10, 40 160x25, 40 160x25",
        \\['', 'overflow:clip', 'contain:style', 'contain:paint', 'contain:layout'].map(s => {
        \\  const c = show('width:200px;font:10px/10px monospace', '<b style="float:left;width:40px;height:30px"></b><div id=b style="' + s + '"><i style="float:left;width:10px;height:25px"></i>x</div>');
        \\  const r = c.querySelector('#b').getBoundingClientRect(), o = c.getBoundingClientRect();
        \\  c.remove();
        \\  return (r.x - o.x) + ' ' + r.width + 'x' + r.height;
        \\}).join(', ')
    );
    // The layer it is in, and the layers of what is in it.
    try expect(page, "b b b a a a", values ++ ".map(s => { const c = show('width:100px', '<div id=a style=\"height:50px;' + s + '\"></div><div id=b style=\"height:50px;margin-top:-30px\"></div>'), r = c.getBoundingClientRect(), id = document.elementFromPoint(r.x + 5, r.y + 30).id; c.remove(); return id }).join(' ')");
    try expect(page, "k k k b b b", values ++ ".map(s => { const c = show('position:relative;width:100px;height:60px', '<div style=\"' + s + '\"><p id=k style=\"position:relative;z-index:5;height:50px\"></p></div><div id=b style=\"position:absolute;top:0;left:0;width:50px;height:50px;z-index:1\"></div>'), r = c.getBoundingClientRect(), id = document.elementFromPoint(r.x + 5, r.y + 30).id; c.remove(); return id }).join(' ')");
}

test "the margins and the floats in a box with layout or paint containment stay in it, and so do its layers" {
    try helpers.onFreshThread(contentsStayIn);
}

fn layoutContainmentHasNoOverflowAndNoBaseline() !void {
    const page = try open();
    defer page.close();
    // What a 10 by 10 box at 395,295 of a container of 400 by 300 adds, a child of 100 by 100 in it; and whether the child is hit.
    try expect(page, "95x95 k, 5x5 k, 5x5 outer, 5x5 k",
        \\['', 'contain:layout', 'contain:content', 'contain:layout;position:relative'].map(s => {
        \\  const c = show('position:relative;width:400px;height:300px;overflow:auto;scrollbar-width:none', '<div style="position:absolute;left:395px;top:295px"><div style="width:10px;height:10px;' + s + '"><p id=k style="width:100px;height:100px"></p></div></div>');
        \\  const size = (c.scrollWidth - 400) + 'x' + (c.scrollHeight - 300);
        \\  c.firstChild.style = 'position:absolute;left:100px;top:100px';
        \\  const r = c.getBoundingClientRect(), id = document.elementFromPoint(r.x + 150, r.y + 105).id;
        \\  c.remove();
        \\  return size + ' ' + id;
        \\}).join(', ')
    );
    try expect(page, "200x400 at 0,250",
        \\(() => {
        \\  const f = document.createElement('iframe');
        \\  f.style = 'width:200px;height:150px;border:0';
        \\  document.body.append(f);
        \\  const d = f.contentDocument, w = f.contentWindow;
        \\  d.open(); d.write('<!doctype html><html style="contain:layout"><style>*{margin:0}</style><div style="width:500px;height:400px"></div>'); d.close();
        \\  w.scrollTo(1000, 1000);
        \\  return d.documentElement.scrollWidth + 'x' + d.documentElement.scrollHeight + ' at ' + w.scrollX + ',' + w.scrollY;
        \\})()
    );
    // The baseline of an inline-block of 60, of its own style and of a child's: with none it stands on its bottom edge.
    try page.run(
        \\globalThis.baseline = (own, child) => {
        \\  const c = show('font:20px/20px monospace;width:400px', '<span id=s style="display:inline-block;height:0;width:0"></span><div id=b style="display:inline-block;width:50px;height:60px;' + own + '"><div style="' + child + '">x</div></div>');
        \\  const above = c.querySelector('#s').getBoundingClientRect().bottom - c.querySelector('#b').getBoundingClientRect().top;
        \\  c.remove();
        \\  return above === 60 ? 'none' : above < 20 ? 'first line' : above;
        \\};
    );
    try expect(page, "first line, first line, none, none, none",
        \\[['', ''], ['contain:paint', 'contain:paint'], ['contain:layout', ''], ['', 'contain:layout'], ['overflow:hidden', '']].map(([own, child]) => baseline(own, child)).join(', ')
    );
    try expect(page, "first line", "baseline('overflow:clip', '')");
}

test "what overflows a box with layout containment scrolls nothing and is hit all the same, and the box has no baseline" {
    try helpers.onFreshThread(layoutContainmentHasNoOverflowAndNoBaseline);
}
