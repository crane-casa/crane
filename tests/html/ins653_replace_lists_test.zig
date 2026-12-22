//! ins653 D22 (GitHub #653): "replace" and "replace all" list the nodes they move in stack buffers
//! that are not filled first (dom.mutation.replaceAll, replace), so what they read of a buffer is
//! what they wrote. The lists are what a mutation record shows: each is held here to exactly the
//! nodes that moved, in tree order, where they fill a part of the buffer, all of it, and more than
//! it (64 nodes, then an allocation).

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn listsAreWhatMoved() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.box = document.body.appendChild(document.createElement('div'));
        \\globalThis.observer = new MutationObserver(() => {});
        \\observer.observe(box, { childList: true });
        \\globalThis.same = (what, list, nodes) => {
        \\  if (list.length !== nodes.length) throw new Error(what + ': ' + list.length + ' nodes listed, ' + nodes.length + ' moved');
        \\  nodes.forEach((node, i) => { if (list[i] !== node) throw new Error(what + ': entry ' + i); });
        \\};
        \\globalThis.record = (what, added, removed) => {
        \\  const records = observer.takeRecords();
        \\  if (records.length !== 1) throw new Error(what + ': ' + records.length + ' records');
        \\  same(what + ' added', records[0].addedNodes, added);
        \\  same(what + ' removed', records[0].removedNodes, removed);
        \\};
        \\globalThis.make = (count) => Array.from({ length: count }, (_, i) => document.createElement(i % 2 ? 'i' : 'b'));
    );
    // Replace all: textContent, innerHTML and replaceChildren, each over what the one before left.
    try page.run(
        \\let there = [];
        \\for (const count of [1, 3, 0, 2, 63, 64, 65, 1]) {
        \\  if (count === 1) box.textContent = 'x'; else box.innerHTML = '<b></b>'.repeat(count);
        \\  const now = [...box.childNodes];
        \\  if (now.length !== count) throw new Error(count + ' children wanted, ' + now.length);
        \\  record('replace all of ' + there.length + ' with ' + count, now, there);
        \\  there = now;
        \\}
        \\const four = make(4);
        \\box.replaceChildren(...four);
        \\record('replaceChildren', four, there);
    );
    // Replace: a node, and fragments that fill a part of the buffer, all of it and more.
    try page.run(
        \\for (const count of [0, 1, 5, 64, 65]) {
        \\  const child = box.children[1];
        \\  const nodes = make(count);
        \\  const fragment = document.createDocumentFragment();
        \\  fragment.append(...nodes);
        \\  box.replaceChild(fragment, child);
        \\  record('replace with a fragment of ' + count, nodes, [child]);
        \\  while (box.childNodes.length < 3) box.append(...make(1));
        \\  observer.takeRecords();
        \\}
        \\const child = box.firstChild, one = make(1)[0];
        \\box.replaceChild(one, child);
        \\record('replace with a node', [one], [child]);
    );
}

test "replace and replace all list exactly the nodes they moved, in a part of their buffer and past it" {
    try helpers.onFreshThread(listsAreWhatMoved);
}
