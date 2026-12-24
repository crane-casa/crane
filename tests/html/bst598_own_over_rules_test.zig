//! The style of an element with a style attribute is the one that its rules make, which every element that they match has, with what the
//! attribute declares computed over it: no cascade of all its declarations. Rows that a script places, what a framework writes into
//! `style`, a page's own `style="width: 40%"`: each such element had a cascade to itself, whatever its rules had given the one before.
//!
//! Held here: how often it is done, and that what comes out is what a rule with the same declarations gives. Debug builds run the whole
//! cascade beside each one and compare every longhand (engine.zig `checkOver`).
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Cache = dom.style.matched_properties_cache.MatchedPropertiesCache;

const Counts = struct { over: u32, hits: u32 };

fn counts(page: helpers.Page) !Counts {
    if (comptime !@hasField(Cache, "over")) return error.EachHasACascadeOfItsOwn;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const cache = engine.matched_properties orelse return error.NoMatchedPropertiesCache;
    return .{ .over = cache.over, .hits = cache.hits };
}

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.row { position: relative; padding: 4px; font-size: 20px; border: 1px solid; margin-left: 3px } .row b { margin: 1px }</style>';
        \\let html = '';
        \\for (let i = 0; i < 100; i++) html += '<div class="row" style="left: ' + i + 'px; width: ' + i + 'em; margin-inline-start: 7px"><b>x</b></div>';
        \\document.body.innerHTML = html;
        \\getComputedStyle(document.body).color;
    );
    const before = try counts(page);
    try page.run(
        \\globalThis.check = (row, i) => {
        \\  const s = getComputedStyle(row), got = [s.left, s.width, s.marginLeft, s.paddingTop, s.position, getComputedStyle(row.firstChild).marginTop].join();
        \\  if (got !== [i + 'px', 20 * i + 'px', '7px', '4px', 'relative', '1px'].join()) throw new Error(i + ': ' + got);
        \\};
        \\Array.from(document.querySelectorAll('.row')).forEach(check);
    );
    const after = try counts(page);
    // The first is one of its kind; the second makes what the others take.
    try testing.expect(after.over - before.over >= 98);
    // What is in them has what it had: each finds the style of the one before.
    try testing.expect(after.hits - before.hits >= 98 + 98);
}

test "bst598 own over rules: rows with a place of their own take what their rules make of a row, and compute the place" {
    try helpers.onFreshThread(rows);
}

fn moves() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.box { position: absolute; width: 10px; font-size: 10px; transition: opacity 0.2s } .wide { width: 30px }</style>';
        \\document.body.innerHTML = '<div class="box" id="box"></div>';
        \\globalThis.box = document.getElementById('box');
        \\globalThis.look = () => { const s = getComputedStyle(box); return s.left + ' ' + s.width + ' ' + s.display; };
        \\box.style.left = '1px'; look();
    );
    const before = try counts(page);
    try page.run(
        \\for (let i = 0; i < 50; i++) {
        \\  box.style.left = i + 'em';
        \\  if (look() !== 10 * i + 'px 10px block') throw new Error(i + ': ' + look());
        \\}
    );
    try testing.expect((try counts(page)).over - before.over >= 48);
    try page.run(
        \\const is = (want) => { if (look() !== want) throw new Error(look() + ', not ' + want); };
        \\box.className = 'box wide'; is('490px 30px block');
        \\box.style.width = '7px'; is('490px 7px block');
        \\box.style.cssText = 'left: 2px; left: 3px'; is('3px 30px block');
        \\document.styleSheets[0].cssRules[0].style.left = '5px'; is('3px 30px block');
        \\document.styleSheets[0].cssRules[0].style.setProperty('left', '5px', 'important'); is('5px 30px block');
        \\box.style.setProperty('left', '6px', 'important'); is('6px 30px block');
        \\box.style.left = 'inherit'; is('5px 30px block');
        \\document.body.style.left = '8px'; is('5px 30px block');
        \\document.styleSheets[0].cssRules[0].style.left = '11px'; is('8px 30px block');
        \\document.body.style.left = '9px'; is('9px 30px block');
        \\box.removeAttribute('style'); is('11px 30px block');
    );
}

test "bst598 own over rules: a style attribute written again and again is computed over the rules' style each time, and follows every other change" {
    try helpers.onFreshThread(moves);
}

fn whatever() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Three elements with the same rules and the same attribute, and one whose rule says what the attribute does.
    try page.run(
        \\const parents = ['display: block', 'display: flex', 'writing-mode: vertical-lr; font-size: 10px', 'justify-items: legacy center; width: 77px', 'container-type: size; width: 200px'];
        \\const rules = ['', 'display: inline', 'position: absolute; float: right', 'display: inline; position: absolute', 'width: 9px !important; margin-left: 1px', 'writing-mode: vertical-rl; direction: rtl', 'overflow: auto; font-size: 2em; line-height: 3',
        \\  'contain: paint; display: grid', 'margin-inline-start: 1px !important; order: 2 !important', '--y: 5px; color-scheme: dark', 'width: 5cqw; transform: rotate(1deg)'];
        \\const texts = ['left: 3px', 'display: none', 'display: flex', 'position: absolute', 'position: static', 'position: absolute; display: inline', 'float: left', 'overflow-x: hidden', 'overflow: clip', 'width: 3em; height: calc(1lh + 2px)',
        \\  'margin-inline-start: 3px; margin-left: 5px', 'margin-left: 5px; margin-inline-start: 3px', 'inset: 1px 2px', 'transform: translate(1em, 10%)', 'opacity: 3', 'background: red', 'background-color: currentcolor; order: 1', 'border: 2px solid',
        \\  'color: red; width: 1em', 'font-size: 30px; width: 1em', 'all: unset', 'width: inherit', 'width: unset; height: initial', 'order: 3 !important', 'contain: strict', 'content-visibility: auto', 'transition: left 1s', '--x: 3px; width: var(--x)',
        \\  'width: var(--y, 3px)', 'margin: var(--y) 2px', 'width: var(--z, revert)', 'width: var(--z)', 'width: 10cqw', 'width: 1cap', 'width: calc(1px * sibling-index())', 'justify-items: legacy', 'grid-area: 1 / 2', 'zoom: 2', 'appearance: none', 'clip-path: inset(1em)', 'columns: 2 3em', 'width: revert', 'width: 1px; width: revert-layer',
        \\  'content: attr(id)', 'counter-reset: a 3', 'width: random(1px, 9px)', 'overflow-x: clip; overflow-y: scroll', 'position: fixed; float: left; display: table-cell'];
        \\const names = ['display', 'position', 'float', 'overflowX', 'overflowY', 'width', 'height', 'left', 'marginLeft', 'marginTop', 'transform', 'opacity', 'backgroundColor', 'borderTopWidth', 'color', 'fontSize', 'order', 'contain', 'justifyItems', 'zoom', 'columnWidth', 'clipPath'];
        \\const sheet = document.head.appendChild(document.createElement('style'));
        \\document.body.innerHTML = '<div id="parent"></div>';
        \\const parent = document.getElementById('parent');
        \\// Every rule with every attribute, below one parent or another.
        \\rules.forEach((r, i) => {
        \\  sheet.textContent = '.c { ' + r + ' }';
        \\  texts.forEach((t, j) => {
        \\    const p = parents[(i + j) % parents.length]; parent.style.cssText = p;
        \\    parent.innerHTML = ('<span class="c" style="' + t + '"></span>').repeat(3) + '<span class="c"></span>';
        \\    const [one, , three, plain] = parent.children;
        \\    const read = (e) => { const s = getComputedStyle(e); return names.map((n) => n + ' ' + s[n]).join('; '); };
        \\    const first = read(one); getComputedStyle(parent.children[1]).display;
        \\    const last = read(three);
        \\    if (first !== last && !/sibling|random/.test(t)) throw new Error('{ ' + p + ' } { ' + r + ' } ' + t + ': ' + last + ', not ' + first);
        \\    getComputedStyle(plain).display;
        \\  });
        \\});
    );
    try testing.expect((try counts(page)).over >= 300);
}

test "bst598 own over rules: whatever a style attribute declares, it comes out as in a cascade of all the declarations" {
    try helpers.onFreshThread(whatever);
}

fn outer() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // A part's rule comes from the tree outside, which wins over the style attribute inside; a layer's rule loses to it.
    try page.run(
        \\document.head.innerHTML = '<style>@layer a { .in { left: 9px } } #host::part(p) { top: 1px }</style>';
        \\document.body.innerHTML = '<div id="host"></div>' + '<i class="in" style="left: 4px"></i>'.repeat(4);
        \\const root = document.getElementById('host').attachShadow({ mode: 'open' });
        \\root.innerHTML = '<style>i { right: 3px }</style>' + '<i part="p" style="top: 2px; right: 5px"></i>'.repeat(4) + '<i style="top: 2px; right: 5px"></i>'.repeat(4);
        \\const read = (tree, selector) => Array.from(tree.querySelectorAll(selector), (e) => { const s = getComputedStyle(e); return s.top + ' ' + s.right + ' ' + s.left; }).join();
        \\const is = (got, want) => { if (got !== Array(4).fill(want).join()) throw new Error(got + ', not ' + want); };
        \\is(read(root, '[part]'), '1px 5px auto');
        \\is(read(root, 'i:not([part])'), '2px 5px auto');
        \\is(read(document, '.in'), 'auto auto 4px');
    );
    try testing.expect((try counts(page)).over >= 4);
}

test "bst598 own over rules: a rule that wins over the style attribute goes on winning" {
    try helpers.onFreshThread(outer);
}
