//! A component is built before it comes to the document: a host, its shadow tree, its children, each of which goes to a slot
//! (GitHub #653; dom.shadow_dom_algorithms tellStylesOfChildren). In a page whose styles were read once, each of those
//! children cost a word to the styles - the slot's document, its engine, its sheets, whether the slot's direction is its
//! nodes' - of nodes that are in no document, where nothing resolves a style: 4,000 instructions a component. The insertion
//! that brings them marks them all.
//!
//! What this file pins: nothing is said for a component out of the document, however its slots change, and something is
//! for one that is in it; and a component whose slots changed while it was out has the styles of one that was built in the
//! document, one that had styles before it was taken out too.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn engineOf(page: helpers.Page) !*dom.style.engine.StyleEngine {
    return dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse error.NoStyleEngine;
}

const page_start =
    \\document.head.innerHTML = '<style>#place { color: rgb(1, 2, 3); } p { margin-left: 1px; }</style>';
    \\globalThis.place = document.body.appendChild(document.createElement('section')); place.id = 'place';
    \\globalThis.pattern = document.createElement('template');
    \\pattern.innerHTML = '<style>.a { color: rgb(10, 0, 0); } .b { color: rgb(0, 20, 0); } .b ::slotted(p) { padding-left: 7px; } ::slotted(h2) { padding-top: 5px; }</style>'
    \\  + '<div class="a"><slot name="title"></slot></div><div class="b"><slot></slot></div>';
    \\globalThis.make = () => {
    \\  const host = document.createElement('div');
    \\  host.attachShadow({ mode: 'open' }).append(pattern.content.cloneNode(true));
    \\  for (const [name, slot] of [['h2', 'title'], ['p', ''], ['p', 'title'], ['b', '']]) { const e = document.createElement(name); if (slot) e.slot = slot; e.textContent = name; host.append(e); }
    \\  host.append('text');
    \\  return host;
    \\};
    \\// Every way a slot's nodes change: a child that comes, goes and takes another name, a slot that goes, comes and takes one.
    \\globalThis.change = (host) => {
    \\  const [h2, p, q, b] = host.children, a = host.shadowRoot.querySelector('.a'), named = a.firstChild, rest = host.shadowRoot.querySelector('.b').firstChild;
    \\  q.slot = ''; p.slot = 'title'; b.remove(); host.prepend(b); named.remove(); a.append(named); rest.name = 'other'; b.slot = 'other'; rest.name = '';
    \\  h2.slot = 'nowhere'; h2.slot = 'title';
    \\};
    \\globalThis.read = (host) => [...host.children].map((e) => { const s = getComputedStyle(e); return [e.localName, s.color, s.marginLeft, s.paddingLeft, s.paddingTop, e.assignedSlot?.name].join(); }).join(' ');
    \\getComputedStyle(place).color;
;

test "the styles hear nothing of the slots of a component that is in no document, and hear of one that is" {
    var page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const engine = try engineOf(page);
    // What comes with the first one: the style engine's record of a sheet, a name's.
    try page.run("change(make());");
    const before = engine.dynamicStateChanges();
    const version = engine.slotVersion();
    try page.run("for (let i = 0; i < 50; i++) change(make());");
    errdefer std.debug.print("told {d} times\n", .{engine.dynamicStateChanges() - before});
    try testing.expectEqual(before, engine.dynamicStateChanges());
    try testing.expectEqual(version, engine.slotVersion());
    // One that is in the document is another thing.
    try page.run("globalThis.inside = place.appendChild(make()); read(inside);");
    const inside = engine.dynamicStateChanges();
    try page.run("change(inside);");
    try testing.expect(engine.dynamicStateChanges() > inside);
}

test "a component whose slots changed while it was in no document has the styles of one whose slots changed in it" {
    var page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\(function () {
        \\  const wrong = [];
        \\  const right = place.appendChild(make()); read(right); change(right);
        \\  const said = read(right);
        \\  if (!said.includes('rgb(10, 0, 0)') || !said.includes('rgb(0, 20, 0)') || !said.includes('7px') || !said.includes('5px')) wrong.push('nothing to compare: ' + said);
        \\  // Built and changed outside; and one that had its styles in the document before it was taken out.
        \\  const outside = make(); change(outside); place.append(outside);
        \\  if (read(outside) !== said) wrong.push('outside: ' + read(outside) + ' for ' + said);
        \\  const out = place.appendChild(make()); read(out); out.remove(); change(out); place.append(out);
        \\  if (read(out) !== said) wrong.push('taken out: ' + read(out) + ' for ' + said);
        \\  // The same with the host left where it is, and what it is in taken out.
        \\  const box = place.appendChild(document.createElement('div')), within = box.appendChild(make()); read(within); box.remove(); change(within); place.append(box);
        \\  if (read(within) !== said) wrong.push('within: ' + read(within) + ' for ' + said);
        \\  if (wrong.length) throw new Error(wrong.join('; '));
        \\})();
    );
}
