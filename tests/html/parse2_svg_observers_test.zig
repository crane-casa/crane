//! What an IntersectionObserver and a ResizeObserver say of an element in a drawing, which had no box for them (GitHub #1096, #1167).
//!
//! The values are those of Chrome 160 and Firefox 162, which differ in three: the box of a line's stroke is Firefox's, exact; the box of an
//! svg element in another is Chrome's, that of what is in it; and a clip path of the target's own hides nothing here, as in Firefox, where
//! Intersection Observer 3.2.7 asks for those of the elements around it, which is Chrome's (Firefox takes none at all).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.said = new Map();
    \\const n = v => Math.round(v * 100) / 100, box = r => [r.x, r.y, r.width, r.height].map(n).join(' '), size = s => n(s[0].inlineSize) + 'x' + n(s[0].blockSize);
    \\const io = new IntersectionObserver(es => es.forEach(e => note(e.target, 'at ' + box(e.boundingClientRect) + ', seen ' + (e.isIntersecting ? box(e.intersectionRect) + ', ' + n(e.intersectionRatio) : 'nothing'))));
    \\const ro = new ResizeObserver(es => es.forEach(e => note(e.target, 'size ' + box(e.contentRect) + ', ' + [e.borderBoxSize, e.contentBoxSize, e.devicePixelContentBoxSize].map(size).join(' '))));
    \\const note = (target, what) => said.set(target.dataset.name, [...(said.get(target.dataset.name) || []), what].sort());
    \\const S = (name, m, attrs = '') => `<svg width=200 height=100 ${attrs} style="position: absolute; left: 0; top: 0; display: block">${m.replace(' X', ` data-name="${name}"`)}</svg>`;
    \\const clip = (id, m) => `<clipPath id=${id}>${m}</clipPath>`;
    \\document.body.innerHTML = [
    \\  S('a rect', '<rect X x=10 y=10 width=20 height=10 />'),
    \\  S('a stroke', '<rect X x=10 y=10 width=20 height=10 stroke=red stroke-width=4 />'),
    \\  S('a line of a stroke', '<line X x1=10 y1=10 x2=30 y2=10 stroke=red stroke-width=4 />'),
    \\  S('a line of none', '<line X x1=10 y1=10 x2=30 y2=10 />'),
    \\  S('a group', '<g X><rect x=10 y=10 width=20 height=10 stroke=red stroke-width=4 /><circle cx=60 cy=30 r=10 /></g>'),
    \\  S('an empty group', '<g X></g>'),
    \\  S('a use', '<defs><rect id=o width=20 height=10 /></defs><use X href="#o" x=5 y=6 />'),
    \\  S('an svg in it', '<svg X x=10 y=10 width=20 height=10><rect width=50 height=50 /></svg>'),
    \\  S('in an svg in it', '<svg x=10 y=10 width=20 height=10><rect X width=50 height=50 /></svg>'),
    \\  S('in one that shows all', '<svg x=10 y=10 width=20 height=10 overflow=visible><rect X width=50 height=50 /></svg>'),
    \\  S('beyond the end', '<rect X x=190 y=10 width=20 height=10 />'),
    \\  S('beyond the end of one that shows all', '<rect X x=190 y=10 width=20 height=10 />', 'overflow=visible'),
    \\  S('outside', '<rect X x=300 y=10 width=20 height=10 />'),
    \\  S('of a clip path', clip('c1', '<rect x=12 y=12 width=5 height=5 />') + '<rect X x=10 y=10 width=20 height=10 clip-path="url(#c1)" />'),
    \\  S('in a clip path', clip('c2', '<rect x=12 y=12 width=5 height=5 />') + '<g clip-path="url(#c2)"><rect X x=10 y=10 width=20 height=10 /></g>'),
    \\  S('in two', clip('c3', '<rect x=12 y=12 width=5 height=5 />') + clip('c4', '<circle cx=10 cy=10 r=5 />') + '<g clip-path="url(#c3)"><g clip-path="url(#c4)"><rect X x=10 y=10 width=20 height=10 /></g></g>'),
    \\  S('in a clip path that is elsewhere', clip('c5', '<rect x=50 y=50 width=5 height=5 />') + '<g clip-path="url(#c5)"><rect X x=10 y=10 width=20 height=10 /></g>'),
    \\  S('turned', '<rect X x=10 y=10 width=20 height=20 transform="rotate(45 20 20)" />'),
    \\  S('hidden', '<rect X x=10 y=10 width=20 height=10 visibility=hidden />'),
    \\  S('not displayed', '<rect X x=10 y=10 width=20 height=10 display=none />'),
    \\  S('of no size', '<rect X x=10 y=10 />'),
    \\  S('an image', '<image X x=10 y=10 width=20 height=10 />'),
    \\  S('in a view box', '<rect X x=1 y=1 width=2 height=3 stroke=red />', 'viewBox="0 0 20 10"'),
    \\  S('a text', '<text X x=10 y=20 font-size=10 font-family=Ahem>hello</text>'),
    \\].join('');
    \\globalThis.targets = Object.fromEntries([...document.querySelectorAll('[data-name]')].map(e => [e.dataset.name, e]));
    \\Object.values(targets).forEach(e => { io.observe(e); ro.observe(e); });
    \\globalThis.read = () => { const all = Object.keys(targets).filter(name => said.has(name)).map(name => name + ': ' + said.get(name).join('; ')).join('\n'); said.clear(); return all; };
;

const at_first =
    \\a rect: at 10 10 20 10, seen 10 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\a stroke: at 8 8 24 14, seen 8 8 24 14, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\a line of a stroke: at 10 8 20 4, seen 10 8 20 4, 1; size 0 0 20 0, 20x0 20x0 20x0
    \\a line of none: at 10 10 20 0, seen 10 10 20 0, 1; size 0 0 20 0, 20x0 20x0 20x0
    \\a group: at 8 8 62 32, seen 8 8 62 32, 1; size 0 0 60 30, 60x30 60x30 60x30
    \\an empty group: at 0 0 0 0, seen 0 0 0 0, 1; size 0 0 0 0, 0x0 0x0 0x0
    \\a use: at 5 6 20 10, seen 5 6 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\an svg in it: at 10 10 50 50, seen 10 10 50 50, 1; size 0 0 50 50, 50x50 50x50 50x50
    \\in an svg in it: at 10 10 50 50, seen 10 10 20 10, 0.08; size 0 0 50 50, 50x50 50x50 50x50
    \\in one that shows all: at 10 10 50 50, seen 10 10 50 50, 1; size 0 0 50 50, 50x50 50x50 50x50
    \\beyond the end: at 190 10 20 10, seen 190 10 10 10, 0.5; size 0 0 20 10, 20x10 20x10 20x10
    \\beyond the end of one that shows all: at 190 10 20 10, seen 190 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\outside: at 300 10 20 10, seen nothing; size 0 0 20 10, 20x10 20x10 20x10
    \\of a clip path: at 10 10 20 10, seen 10 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\in a clip path: at 10 10 20 10, seen 12 12 5 5, 0.13; size 0 0 20 10, 20x10 20x10 20x10
    \\in two: at 10 10 20 10, seen 12 12 3 3, 0.05; size 0 0 20 10, 20x10 20x10 20x10
    \\in a clip path that is elsewhere: at 10 10 20 10, seen nothing; size 0 0 20 10, 20x10 20x10 20x10
    \\turned: at 5.86 5.86 28.28 28.28, seen 5.86 5.86 28.28 28.28, 1; size 0 0 20 20, 20x20 20x20 20x20
    \\hidden: at 10 10 20 10, seen 10 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\not displayed: at 0 0 0 0, seen nothing; size 0 0 0 0, 0x0 0x0 0x0
    \\of no size: at 0 0 0 0, seen 0 0 0 0, 1; size 0 0 0 0, 0x0 0x0 0x0
    \\an image: at 10 10 20 10, seen 10 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\in a view box: at 5 5 30 40, seen 5 5 30 40, 1; size 0 0 2 3, 2x3 2x3 2x3
    \\a text: at 10 12 50 10, seen 10 12 50 10, 1; size 0 0 50 10, 50x10 50x10 50x10
;

const changes =
    \\targets['a rect'].setAttribute('y', 500);
    \\targets['a stroke'].style.width = '50px';
    \\targets['a group'].append(Object.assign(document.createElementNS('http://www.w3.org/2000/svg', 'rect')));
    \\targets['a group'].lastChild.setAttribute('width', 100), targets['a group'].lastChild.setAttribute('height', 5);
    \\document.getElementById('o').setAttribute('width', 30);
    \\targets['turned'].setAttribute('transform', 'scale(1.5)');
    \\targets['in a clip path'].parentNode.previousElementSibling.firstChild.setAttribute('x', 100);
    \\targets['not displayed'].removeAttribute('display');
    \\targets['a text'].firstChild.data = 'hi';
;

/// Only what changed: a transform changes no size, and what is seen as a whole still tells nobody.
const after_them =
    \\a rect: at 10 500 20 10, seen nothing
    \\a stroke: size 0 0 50 10, 50x10 50x10 50x10
    \\a group: size 0 0 100 40, 100x40 100x40 100x40
    \\a use: size 0 0 30 10, 30x10 30x10 30x10
    \\in a clip path: at 10 10 20 10, seen nothing
    \\not displayed: at 10 10 20 10, seen 10 10 20 10, 1; size 0 0 20 10, 20x10 20x10 20x10
    \\a text: size 0 0 20 10, 20x10 20x10 20x10
;

fn expectSaid(page: helpers.Page, want: []const u8) !void {
    try page.settle();
    const said = try page.evaluate("read()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn observed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try expectSaid(page, at_first);
    try page.run(changes);
    try expectSaid(page, after_them);
    try page.run("io.disconnect(); ro.disconnect();");
}

test "an observer hears of an element in a drawing (GitHub #1096)" {
    try helpers.onFreshThread(observed);
}
