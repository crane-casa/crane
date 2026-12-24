//! Where an SVG element is in its drawing: ownerSVGElement, viewportElement and svg.getElementById(), which answered null for every
//! element (GitHub #1093). What SVG 2 says of them (4.4.1, 5.13.2, 8.8), asked of Chrome 160, Firefox 162 and Safari 27.3 too; the places
//! where those differ are marked.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn fragments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const NS = 'http://www.w3.org/2000/svg', failures = [];
        \\  const el = (tag, ...kids) => { const e = document.createElementNS(NS, tag); e.append(...kids); return e; };
        \\  const h = (tag, ...kids) => { const e = document.createElement(tag); e.append(...kids); return e; };
        \\  const show = v => v === null ? 'null' : v === undefined ? 'undefined' : v.localName + (v.id && '#' + v.id);
        \\  const same = (what, got, want) => { if (got !== want) failures.push(what + ' is ' + show(got) + ', not ' + show(want)); };
        \\  const both = (what, e, owner, viewport = owner) => { same(what + '.ownerSVGElement', e.ownerSVGElement, owner); same(what + '.viewportElement', e.viewportElement, viewport); };
        \\  for (const attached of [false, true]) {
        \\    const w = attached ? 'in the document, ' : '';
        \\    // Whatever holds it, the svg element above is the drawing. (Chrome and Safari say that an image is the viewport of what is in it,
        \\    // Firefox that a foreignObject's own SVG children are in no drawing.)
        \\    for (const tag of ['a', 'clipPath', 'defs', 'desc', 'foreignObject', 'g', 'image', 'marker', 'mask', 'pattern', 'switch', 'text', 'use', 'nothing-known']) {
        \\      const rect = el('rect'), holder = el(tag, rect), svg = el('svg', holder);
        \\      if (attached) document.body.append(svg);
        \\      both(w + 'rect in ' + tag, rect, svg), both(w + tag, holder, svg), both(w + 'svg around ' + tag, svg, null);
        \\      svg.remove();
        \\    }
        \\    const deep = el('circle'), inner = el('svg', el('g', deep)), beside = el('path'), outer = el('svg', el('g', el('g', inner)), beside);
        \\    if (attached) document.body.append(h('div', outer));
        \\    both(w + 'circle of the inner svg', deep, inner), both(w + 'inner svg', inner, outer), both(w + 'path of the outer svg', beside, outer);
        \\    inner.remove();
        \\    both(w + 'inner svg, taken out', inner, null), both(w + 'its circle', deep, inner);
        \\  }
        \\  // A foreignObject's content is no part of the drawing: an svg element there begins another. (Chrome and Safari give its viewportElement
        \\  // as the svg around the foreignObject.)
        \\  for (const between of [null, h('div'), el('g')]) {
        \\    const rect = el('rect'), svg = el('svg', rect), holder = el('foreignObject'), outer = el('svg', holder);
        \\    between ? holder.append(between) : 0; (between || holder).append(svg);
        \\    both('svg in a foreignObject, in ' + show(between), svg, between && between.localName === 'g' ? outer : null), both('its rect', rect, svg);
        \\  }
        \\  // Below an HTML element, and of no drawing at all.
        \\  const stray = el('rect'), box = h('div', stray), around = el('svg', el('foreignObject', box));
        \\  both('rect in a div of a foreignObject', stray, around);  // Firefox: null
        \\  both('g of no svg', el('g'), null), both('rect in a div', h('p', el('rect')).firstChild, null), both('svg in a div', h('div', el('svg')).firstChild, null);
        \\  // A symbol gives its content its viewport. (Firefox: the svg around it.)
        \\  const shape = el('rect'), symbol = el('symbol', el('g', shape)), sheet = el('svg', symbol);
        \\  both('rect in a symbol', shape, sheet, symbol), both('symbol', symbol, sheet);
        \\  // A tree's ancestors end at its root. (Chrome and Safari go on at the host.)
        \\  const host = h('div'), root = host.attachShadow({ mode: 'open' }), loose = el('rect'), own = el('svg', el('rect')); root.append(loose, own);
        \\  const holds = el('svg', el('foreignObject', host));
        \\  both('rect right in a shadow root', loose, null), both('svg in a shadow root', own, null), both('its rect', own.firstChild, own);
        \\  const file = document.implementation.createDocument(NS, 'svg'), mark = file.createElementNS(NS, 'path'); file.documentElement.append(mark);
        \\  both('path of an SVG document', mark, file.documentElement), both('its root', file.documentElement, null);
        \\
        \\  // getElementById: of the element's own content, the first in tree order.
        \\  const id = (e, id) => { e.id = id; return e; };
        \\  for (const attached of [false, true]) {
        \\    const w = attached ? 'in the document, ' : '', first = id(el('rect'), 'twice'), second = id(el('rect'), 'twice'), bold = id(h('b'), 'bold'), none = id(el('g'), 'null');
        \\    const svg = id(el('svg', el('g', first), second, el('foreignObject', h('div', bold)), none), 'itself'), before = id(h('i'), 'twice'), away = id(h('i'), 'away');
        \\    if (attached) document.body.append(before, svg, away);
        \\    const find = (name, want) => same(w + "getElementById('" + name + "')", svg.getElementById(name), want);
        \\    find('twice', first), find('bold', bold), find('itself', null), find('away', null), find('nothing', null), find('', null), find(null, none);
        \\    first.remove(), find('twice', second);
        \\    second.id = 'once', find('twice', null), find('once', second);
        \\    second.replaceWith(first), find('once', null), find('twice', first);
        \\    before.remove(), svg.remove(), away.remove();
        \\  }
        \\  const threw = (run) => { try { run(); } catch (error) { return error.name; } return 'nothing'; };
        \\  if (threw(() => el('svg').getElementById()) !== 'TypeError') failures.push('getElementById() threw ' + threw(() => el('svg').getElementById()));
        \\  return failures.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "an SVG element knows its svg element and its viewport, and an svg element finds its content by ID (GitHub #1093)" {
    try helpers.onFreshThread(fragments);
}

/// What a use element shows is in its shadow tree, whose elements go on at the use element, as in Firefox. Script meets them as the
/// target of an image that cannot be decoded: a clone has its handler attribute (Chrome and Safari make no such image).
fn instances() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.said = [];
        \\const at = (v, root) => v === null ? 'null' : v.localName + '#' + v.id + (v.getRootNode() === root && root !== document ? '*' : '');
        \\globalThis.look = (e, name) => {
        \\  const root = e.getRootNode(), top = root === document ? e.parentNode : root.firstChild;
        \\  said.push([name + (root === document ? '' : ', instance'), at(e.ownerSVGElement, root), at(e.viewportElement, root), 'above it', at(top.ownerSVGElement, root), at(top.viewportElement, root)].join(' '));
        \\};
        \\const image = name => `<image href="data:image/png;base64,AAAA" onerror="look(this, '${name}')" />`;
        \\document.body.innerHTML = `<svg id=drawing><symbol id=sign>${image('symbol')}</symbol><g id=group>${image('g')}</g><svg id=nested>${image('svg')}</svg>` +
        \\  '<g><use href="#sign" /><use href="#nested" /></g><svg id=other><use href="#group" /></svg></svg>';
        \\document.documentElement.offsetHeight;
    );
    try page.settle();
    const said = try page.evaluate("said.sort().join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\g svg#drawing svg#drawing above it svg#drawing svg#drawing
        \\g, instance svg#other svg#other above it svg#other svg#other
        \\svg svg#nested svg#nested above it svg#drawing svg#drawing
        \\svg, instance svg#nested* svg#nested* above it svg#drawing svg#drawing
        \\symbol svg#drawing symbol#sign above it svg#drawing svg#drawing
        \\symbol, instance svg#drawing symbol#sign* above it svg#drawing svg#drawing
    , said);
}

test "an element in a use element's shadow tree is in the drawing of the use element (GitHub #1093)" {
    try helpers.onFreshThread(instances);
}
