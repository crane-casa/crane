//! A TreeWalker's steps, against DOM 6.3's algorithms written out in script over the nodes' own getters (GitHub #785): random
//! walks over random trees, of every kind of node, with and without a filter, while the tree changes under the walker, from
//! roots in the document, in no document and in another, and from nodes the root does not contain. A walker with no filter
//! is answered by a direct member (engines/v8 direct_members.zig), one with a filter by the generic callback, and so is every
//! walker once more, with the direct members turned off.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

const reference =
    \\globalThis.Spec = class {
    \\  constructor(root, show, filter) { this.root = root; this.currentNode = root; this.show = show; this.filter = filter; }
    \\  judge(node) {
    \\    if (!(this.show & (1 << (node.nodeType - 1)))) return 3;
    \\    return this.filter ? this.filter(node) : 1;
    \\  }
    \\  parentNode() {
    \\    let node = this.currentNode;
    \\    while (node !== null && node !== this.root) {
    \\      node = node.parentNode;
    \\      if (node !== null && this.judge(node) === 1) return this.currentNode = node;
    \\    }
    \\    return null;
    \\  }
    \\  children(first) {
    \\    let node = first ? this.currentNode.firstChild : this.currentNode.lastChild;
    \\    while (node !== null) {
    \\      const result = this.judge(node);
    \\      if (result === 1) return this.currentNode = node;
    \\      if (result === 3) {
    \\        const child = first ? node.firstChild : node.lastChild;
    \\        if (child !== null) { node = child; continue; }
    \\      }
    \\      while (node !== null) {
    \\        const sibling = first ? node.nextSibling : node.previousSibling;
    \\        if (sibling !== null) { node = sibling; break; }
    \\        const parent = node.parentNode;
    \\        if (parent === null || parent === this.root || parent === this.currentNode) return null;
    \\        node = parent;
    \\      }
    \\    }
    \\    return null;
    \\  }
    \\  firstChild() { return this.children(true); }
    \\  lastChild() { return this.children(false); }
    \\  siblings(next) {
    \\    let node = this.currentNode;
    \\    if (node === this.root) return null;
    \\    for (;;) {
    \\      let sibling = next ? node.nextSibling : node.previousSibling;
    \\      while (sibling !== null) {
    \\        node = sibling;
    \\        const result = this.judge(node);
    \\        if (result === 1) return this.currentNode = node;
    \\        sibling = next ? node.firstChild : node.lastChild;
    \\        if (result === 2 || sibling === null) sibling = next ? node.nextSibling : node.previousSibling;
    \\      }
    \\      node = node.parentNode;
    \\      if (node === null || node === this.root) return null;
    \\      if (this.judge(node) === 1) return null;
    \\    }
    \\  }
    \\  nextSibling() { return this.siblings(true); }
    \\  previousSibling() { return this.siblings(false); }
    \\  previousNode() {
    \\    let node = this.currentNode;
    \\    while (node !== this.root) {
    \\      let sibling = node.previousSibling;
    \\      while (sibling !== null) {
    \\        node = sibling;
    \\        let result = this.judge(node);
    \\        while (result !== 2 && node.hasChildNodes()) { node = node.lastChild; result = this.judge(node); }
    \\        if (result === 1) return this.currentNode = node;
    \\        sibling = node.previousSibling;
    \\      }
    \\      if (node === this.root || node.parentNode === null) return null;
    \\      node = node.parentNode;
    \\      if (this.judge(node) === 1) return this.currentNode = node;
    \\    }
    \\    return null;
    \\  }
    \\  nextNode() {
    \\    let node = this.currentNode, result = 1;
    \\    for (;;) {
    \\      while (result !== 2 && node.hasChildNodes()) {
    \\        node = node.firstChild;
    \\        result = this.judge(node);
    \\        if (result === 1) return this.currentNode = node;
    \\      }
    \\      let sibling = null, temporary = node;
    \\      while (temporary !== null) {
    \\        if (temporary === this.root) return null;
    \\        sibling = temporary.nextSibling;
    \\        if (sibling !== null) { node = sibling; break; }
    \\        temporary = temporary.parentNode;
    \\      }
    \\      if (sibling === null) return null;
    \\      result = this.judge(node);
    \\      if (result === 1) return this.currentNode = node;
    \\    }
    \\  }
    \\};
    \\globalThis.steps = ['parentNode', 'firstChild', 'lastChild', 'previousSibling', 'nextSibling', 'previousNode', 'nextNode'];
    \\// One random walk: 'ok', or where the walker and the algorithms part.
    \\globalThis.walk = (seed, filtered) => {
    \\  let state = seed * 2654435761 >>> 0 || 1;
    \\  const random = (below) => { state ^= state << 13; state ^= state >>> 17; state ^= state << 5; return (state >>> 0) % below; };
    \\  const owners = [document, document.implementation.createHTMLDocument('')];
    \\  const tops = [document.body.appendChild(document.createElement('div')), document.createElement('div'), owners[1].body, document.createDocumentFragment()];
    \\  const make = (owner) => [() => owner.createElement('b'), () => owner.createElement('i'), () => owner.createElement('p'), () => owner.createTextNode('x'), () => owner.createComment('c'), () => owner.createProcessingInstruction('pi', '')][random(6)]();
    \\  const nodes = [...tops];
    \\  const grow = () => {
    \\    const parents = nodes.filter((node) => node.nodeType === 1 || node.nodeType === 11), parent = parents[random(parents.length)];
    \\    const node = make(parent.ownerDocument);
    \\    parent.insertBefore(node, parent.childNodes[random(parent.childNodes.length + 1)] || null);
    \\    nodes.push(node);
    \\  };
    \\  while (nodes.length < 60) grow();
    \\  const mark = new Map(nodes.map((node) => [node, 1 + random(3)]));
    \\  const filter = !filtered ? null : random(3) === 0 ? () => 1 : (node) => mark.get(node) || 3;
    \\  const roots = [...nodes, document, owners[1], document.documentElement], root = roots[random(roots.length)];
    \\  const show = random(2) ? 0xFFFFFFFF : [1, 4, 128, 1 | 4, 1 | 64 | 1024, 0][random(6)];
    \\  const walker = document.createTreeWalker(root, show, random(2) ? filter : filter && { acceptNode: filter }), spec = new Spec(root, show, filter);
    \\  const said = [];
    \\  for (let i = 0; i < 400; i++) {
    \\    if (random(14) === 0) {
    \\      walker.currentNode = spec.currentNode = nodes[random(nodes.length)];
    \\      said.push('set');
    \\    } else if (random(18) === 0) {
    \\      const node = nodes[4 + random(nodes.length - 4)], parent = nodes[random(nodes.length)];
    \\      try { random(4) ? parent.appendChild(node) : node.remove(); } catch {}
    \\      said.push('change');
    \\    }
    \\    const step = steps[random(7)], got = walker[step](), wanted = spec[step]();
    \\    said.push(step);
    \\    if (got !== wanted || walker.currentNode !== spec.currentNode) return 'seed ' + seed + ', step ' + i + ': ' + said.slice(-6) + ' gave ' + (got && got.nodeName) + ' for ' + (wanted && wanted.nodeName);
    \\  }
    \\  tops[0].remove();
    \\  return 'ok';
    \\};
    \\globalThis.walks = (from, to, filtered) => { for (let seed = from; seed < to; seed++) { const said = walk(seed, filtered); if (said !== 'ok') return said; } return 'ok'; };
    \\'ok'
;

test "random walks of a TreeWalker step as DOM's algorithms do, answered directly, generically and through a filter" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(reference);
    const direct = if (counts) try fixture.counter("direct_member_calls") else 0;
    try fixture.expectOk("walks(1, 41, false)");
    // The steps, beside the reads of the nodes and the walker around them.
    if (counts) try testing.expect(try fixture.counter("direct_member_calls") - direct > 40 * 400);
    try fixture.collect();
    try fixture.expectOk("walks(41, 61, true)");
    const generic = dom.node_steps.overrideDirectForTest(false);
    defer generic.restore();
    try fixture.expectOk("walks(1, 21, false)");
    try fixture.expectOk("walks(41, 51, true)");
}

test "a TreeWalker's step with no filter is one direct call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.walker = document.createTreeWalker(el); globalThis.asked = document.createTreeWalker(el, 0xFFFFFFFF, () => 1); 'ok'");
    // `el` holds `span`, a text and `b`; `span` a text.
    const round = "if (walker.firstChild() === span) k++; if (walker.firstChild() === text) k++; if (walker.parentNode() === span) k++; " ++
        "if (walker.nextSibling() === el.childNodes[1]) k++; if (walker.previousSibling() === span) k++; if (walker.nextNode() === text) k++; " ++
        "if (walker.previousNode() === span) k++; if (walker.previousNode() === el) k++; if (walker.lastChild() === el.lastChild) k++; if (walker.parentNode() === el) k++;";
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("(() => { let k = 0; " ++ round ++ " return k === 10 ? 'ok' : 'k=' + k; })()");
    // The ten steps, and four reads of `el`'s children.
    const made = try fixture.counter("direct_member_calls") - before;
    try testing.expect(made >= 10 and made <= 16);
    const asked = try fixture.counter("direct_member_calls");
    try fixture.expectOk("asked.nextNode() === span && asked.nextNode() === text ? 'ok' : 'no'");
    try testing.expectEqual(asked, try fixture.counter("direct_member_calls"));
}

test "a TreeWalker goes over nodes no script has seen, and keeps the one it is at" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.host = document.body.appendChild(document.createElement('div'));
        \\host.innerHTML = '<ul>' + '<li>a<b>b</b><!--c--></li>'.repeat(50) + '</ul>';
        \\globalThis.walker = document.createTreeWalker(host, 1);
        \\const names = [];
        \\while (walker.nextNode()) names.push(walker.currentNode.nodeName);
        \\names.join() === ['UL', ...Array(50).fill(['LI', 'B']).flat()].join() ? 'ok' : names.join()
    );
    // Its node leaves the tree, which goes; nothing else names it.
    try fixture.expectOk("walker.currentNode = host.querySelectorAll('b')[49]; walker.currentNode.id = 'kept'; host.remove(); host.innerHTML = ''; host = null; 'ok'");
    try fixture.collect();
    try fixture.expectOk("walker.currentNode.id === 'kept' && walker.nextNode() === null && walker.parentNode() !== null && walker.currentNode.nodeName === 'LI' && walker.lastChild().nodeName === 'B' ? 'ok' : walker.currentNode.nodeName");
}
