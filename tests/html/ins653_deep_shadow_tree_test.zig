//! A change of a shadow tree's sheets makes the styles of its elements, and of the shadow trees under it, be computed
//! again (dom.style invalidation.zig, invalidateShadowScope). The walk for that called itself for each child and each
//! shadow root, so a tree 260,000 deep in a shadow root overflowed the stack at the next style read (GitHub #796).

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn deepLightTree() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id="host"></div><p id="other"></p>';
        \\globalThis.host = document.getElementById('host');
        \\globalThis.shadow = host.attachShadow({ mode: 'open' });
        \\globalThis.sheet = (text) => { const s = document.createElement('style'); s.textContent = text; shadow.prepend(s); return s; };
        \\globalThis.first = sheet(':host { color: rgb(1, 0, 0) } .last { color: rgb(1, 1, 0) }');
        \\const upper = document.createElement('div');
        \\let bottom = upper;
        \\for (let depth = 1; depth < 260000; depth *= 2) {
        \\  bottom.appendChild(upper.cloneNode(true));
        \\  while (bottom.firstChild) bottom = bottom.firstChild;
        \\}
        \\shadow.append(upper);
        \\globalThis.last = shadow.appendChild(document.createElement('b'));
        \\last.className = 'last';
        \\globalThis.colors = () => [host, last, document.getElementById('other')].map((e) => getComputedStyle(e).color).join(' ');
        \\if (colors() !== 'rgb(1, 0, 0) rgb(1, 1, 0) rgb(0, 0, 0)') throw new Error('at first: ' + colors());
    );
    // One sheet more, then its rules edited, then it goes.
    try page.run(
        \\globalThis.second = sheet('.last { color: rgb(2, 2, 0) !important }');
        \\if (colors() !== 'rgb(1, 0, 0) rgb(2, 2, 0) rgb(0, 0, 0)') throw new Error('with another sheet: ' + colors());
        \\second.textContent = ':host { color: rgb(3, 0, 0) !important }';
        \\if (colors() !== 'rgb(3, 0, 0) rgb(1, 1, 0) rgb(0, 0, 0)') throw new Error('with it edited: ' + colors());
        \\second.remove();
        \\if (colors() !== 'rgb(1, 0, 0) rgb(1, 1, 0) rgb(0, 0, 0)') throw new Error('without it: ' + colors());
    );
}

test "a sheet added to, edited in or removed from a shadow tree 260,000 deep changes its elements' styles" {
    try helpers.onFreshThread(deepLightTree);
}

/// Shadow trees in shadow trees, with elements before and after each host: every one is reached, and in none is one missed.
fn nestedShadowTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id="host"></div>';
        \\globalThis.root = document.getElementById('host').attachShadow({ mode: 'open' });
        \\globalThis.all = [];
        \\const inside = (host) => { const tree = host.attachShadow({ mode: 'open' }); tree.append(document.createElement('slot')); return tree; };
        \\const fill = (into, levels) => {
        \\  for (let i = 0; i < 3; i++) {
        \\    const e = into.appendChild(document.createElement('div'));
        \\    all.push(e, e.appendChild(document.createElement('i')));
        \\    if (levels > 0) fill(i === 1 ? e : inside(e), levels - 1);
        \\  }
        \\};
        \\fill(root, 3);
        \\globalThis.sheet = root.appendChild(document.createElement('style'));
        \\globalThis.wrong = (color) => all.filter((e) => getComputedStyle(e).color !== color).length;
        \\sheet.textContent = 'div, i { color: rgb(1, 0, 0) }';
        \\if (wrong('rgb(1, 0, 0)') === all.length) throw new Error('the sheet matches nothing');
        \\sheet.textContent = ':host { color: rgb(2, 0, 0) }';
        \\if (wrong('rgb(2, 0, 0)') !== 0) throw new Error(wrong('rgb(2, 0, 0)') + ' of ' + all.length + ' elements inherit the old color');
        \\sheet.textContent = ':host { color: rgb(3, 0, 0) }';
        \\if (wrong('rgb(3, 0, 0)') !== 0) throw new Error(wrong('rgb(3, 0, 0)') + ' of ' + all.length + ' elements inherit the color before');
    );
}

test "a sheet of a shadow tree changes what the shadow trees under it inherit, wherever their hosts are" {
    try helpers.onFreshThread(nestedShadowTrees);
}
