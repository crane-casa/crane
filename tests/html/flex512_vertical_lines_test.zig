//! Text and blocks in a vertical writing mode (CSS Writing Modes 4 3, 6 and 7; GitHub #1431): the lines go down, and the next one is to the left or to the right; the blocks stand beside one
//! another; a box is as wide as its lines are thick, whatever it is in; and it scrolls from the side where its first line is. Until then each had its lines from left to right all the same.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn stands() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.insertAdjacentHTML('beforeend', '<style>body { margin: 0 } .p { position: relative; font: 10px/1 Ahem; width: 300px } .rl { writing-mode: vertical-rl } .lr { writing-mode: vertical-lr } .up { writing-mode: sideways-lr } td, table { padding: 0; border-spacing: 0 }</style>');
        \\const pages = {
        \\  'a flex item': '<div style="display:flex;width:200px"><div t=a class=rl>XXX XX</div><div t=b>XX</div></div>',
        \\  'its lines, from the right': '<div t=a class=rl style="width:100px;height:50px">XXX XX</div>',
        \\  'its lines, from the left': '<div t=a class=lr style="width:100px;height:50px">XXX XX</div>',
        \\  'lines that go up': '<div t=a class=up style="width:100px;height:50px">XXX XX</div>',
        \\  'blocks beside one another': '<div class=rl style="width:100px;height:50px"><div t=a style="width:20px"></div><div t=b style="width:30px;margin-right:5px">X</div></div>',
        \\  'as wide as its lines': '<div t=a class=rl style="float:left;height:50px;padding:1px 2px">XXX XX<br>X</div>',
        \\  'an inline-block': '<div>X<span t=a class=rl style="display:inline-block">XX<br>X</span><span t=b>X</span></div>',
        \\  'a grid item': '<div style="display:grid;grid-template-columns:auto auto;width:fit-content"><div t=a class=rl>XXXX</div><div t=b>XX</div></div>',
        \\  'a table': '<table t=c class=rl><tr><td t=a>XXX<td t=b>X<tr><td>X<td>XX</table>',
        \\  'a float in it': '<div class=rl style="width:100px;height:60px"><span t=a style="float:left;width:20px;height:20px"></span><span t=b>XXXX X</span></div>',
        \\  'positioned': '<div class=rl style="position:relative;width:100px;height:60px"><div t=a style="position:absolute;inset-block-start:10px;inset-inline-start:5px">XX</div></div>',
        \\  'pictures that say no size': '<style>.k > * { display: block; border: 0 }</style><div class="lr k" style="height:200px"><svg t=a></svg><video t=b></video><canvas t=c></canvas><iframe t=d></iframe><svg t=e style="width:60px"></svg><svg t=f style="height:60px"></svg></div>',
        \\};
        \\const rects = (e) => { const r = document.createRange(); r.selectNodeContents(e); return [...r.getClientRects()]; };
        \\globalThis.places = Object.entries(pages).map(([name, html]) => {
        \\  document.body.innerHTML = `<div class=p>${html}</div>`; const p = document.querySelector('.p').getBoundingClientRect();
        \\  const say = (r) => [r.x - p.x, r.y - p.y, r.width, r.height].map(Math.round).join();
        \\  return name + ': ' + [...document.querySelectorAll('[t]')].map((e) => { const own = !e.firstElementChild && e.firstChild ? ' [' + rects(e).map(say).join(' ') + ']' : ''; return e.getAttribute('t') + '=' + say(e.getBoundingClientRect()) + own; }).join(' | ');
        \\}).join('\n');
        \\document.body.innerHTML = '<div id=s class=rl style="font: 10px/1 Ahem; width: 50px; height: 30px; overflow: auto; scrollbar-width: none"><div style="width: 200px"><b id=x>XX</b></div></div>';
        \\const s = document.getElementById('s'); s.scrollLeft = -40; const at = document.getElementById('x').getBoundingClientRect();
        \\globalThis.scrolls = [s.scrollWidth, s.clientWidth, s.scrollLeft, Math.round(at.x), getComputedStyle(s).width, getComputedStyle(s).height, (s.scrollLeft = 10, s.scrollLeft), document.elementFromPoint(at.x - 38, 5)?.id].join();
    );
    const places = try page.evaluate("places");
    defer testing.allocator.free(places);
    // Chrome 160, Firefox 162 and Safari 27.3 say the same.
    try testing.expectEqualStrings(
        \\a flex item: a=0,0,10,60 [0,0,10,60] | b=10,0,20,60 [10,0,20,10]
        \\its lines, from the right: a=0,0,100,50 [90,0,10,30 80,0,10,20]
        \\its lines, from the left: a=0,0,100,50 [0,0,10,30 10,0,10,20]
        \\lines that go up: a=0,0,100,50 [0,20,10,30 10,30,10,20]
        \\blocks beside one another: a=80,0,20,50 | b=45,0,30,50 [65,0,10,10]
        \\as wide as its lines: a=0,0,34,52
        \\an inline-block: a=10,0,20,20 | b=30,12,10,10 [30,12,10,10]
        \\a grid item: a=0,0,10,40 [0,0,10,40] | b=10,0,20,40 [10,0,20,10]
        \\a table: c=0,0,20,50 | a=10,0,10,30 [10,0,10,30] | b=10,30,10,20 [10,30,10,10]
        \\a float in it: a=80,0,20,20 | b=80,20,20,40 [90,20,10,40 80,20,10,10]
        \\positioned: a=80,5,10,20 [80,5,10,20]
        \\pictures that say no size: a=0,0,300,150 | b=300,0,300,150 | c=600,0,300,150 | d=900,0,300,150 | e=1200,0,60,150 | f=1260,0,300,60
    , places);
    const scrolls = try page.evaluate("scrolls");
    defer testing.allocator.free(scrolls);
    try testing.expectEqualStrings("200,50,-40,80,50px,30px,0,x", scrolls);
}

test "what is in a vertical writing mode stands where Chrome, Firefox and Safari have it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(stands);
}

fn paddings() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.said = ['', 'writing-mode: vertical-rl', 'writing-mode: vertical-lr; direction: rtl'].map((style) => {
        \\  document.body.innerHTML = `<div style="${style}"><input><button>x</button><input type=submit><input type=checkbox><textarea></textarea></div>`;
        \\  return [...document.body.firstChild.children].map((e) => { const s = getComputedStyle(e); return s.padding + ' ' + s.margin; }).join(' | ').replaceAll('px', '');
        \\}).join('\n');
    );
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\1 2 0 | 1 6 0 | 1 6 0 | 0 3 3 3 4 | 2 0
        \\2 1 0 | 6 1 0 | 6 1 0 | 0 3 3 3 4 | 2 0
        \\2 1 0 | 6 1 0 | 6 1 0 | 0 3 3 3 4 | 2 0
    , said);
}

test "the padding of a text field and of a button lies along its lines, in Chrome, Firefox and Safari alike" {
    try helpers.onFreshThread(paddings);
}

fn fields() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.insertAdjacentHTML('beforeend', '<style>body { margin: 0 } textarea { appearance: none; box-sizing: border-box; inline-size: 60px; block-size: 50px; margin: 0; border: 2px solid; padding: 3px; overflow: hidden; font: 16px/1 Ahem }</style>');
        \\globalThis.said = ['horizontal-tb', 'vertical-rl', 'vertical-lr', 'sideways-lr'].map((mode) => ['auto', 'first'].map((source) => {
        \\  document.body.innerHTML = `<div id=g style="block-size: 200px; inline-size: 300px; font: 20px/1 Ahem; writing-mode: ${mode}"><i id=a style="display: inline-block; inline-size: 10px">X</i><textarea id=t style="baseline-source: ${source}">XX</textarea></div>`;
        \\  const [g, a, t] = ['g', 'a', 't'].map((id) => document.getElementById(id).getBoundingClientRect()); return [a.x - g.x, a.y - g.y, t.x - g.x, t.y - g.y].map(Math.round).join();
        \\}).join(' ')).join('\n');
    );
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    // Chrome 160. (Firefox 162 has the first the same but in the row for `first`, where it stands on the edge.)
    try testing.expectEqualStrings(
        \\0,34,10,0 0,2,10,0
        \\165,0,150,10 177,0,150,10
        \\15,0,0,10 3,0,0,10
        \\34,290,0,230 2,290,0,230
    , said);
}

test "a text area stands on its first line where baseline-source says so, whichever way its lines run" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(fields);
}
