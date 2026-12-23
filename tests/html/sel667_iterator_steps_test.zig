//! A NodeIterator's steps, against DOM 6.1's algorithms written out in script over the nodes' own getters (GitHub #785): random
//! runs over random trees, of every kind of node, with and without a filter, while nodes leave the tree under the iterator and
//! come back elsewhere. An iterator with no filter is answered by a direct member (engines/v8 direct_members.zig), one with a
//! filter by the generic callback, and so is every iterator once more, with the direct members turned off.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

const reference =
    \\globalThis.Spec = class {
    \\  constructor(root, show, filter) { this.root = this.referenceNode = root; this.pointerBeforeReferenceNode = true; this.show = show; this.filter = filter; }
    \\  judge(node) {
    \\    if (!(this.show & (1 << (node.nodeType - 1)))) return 3;
    \\    return this.filter ? this.filter(node) : 1;
    \\  }
    \\  // The iterator collection: the inclusive descendants of the root, in tree order.
    \\  following(node) {
    \\    if (node.firstChild) return node.firstChild;
    \\    for (; node !== this.root; node = node.parentNode) if (node.nextSibling) return node.nextSibling;
    \\    return null;
    \\  }
    \\  preceding(node) {
    \\    if (node === this.root) return null;
    \\    if (!node.previousSibling) return node.parentNode;
    \\    for (node = node.previousSibling; node.lastChild; node = node.lastChild);
    \\    return node;
    \\  }
    \\  traverse(next) {
    \\    let node = this.referenceNode, before = this.pointerBeforeReferenceNode;
    \\    do {
    \\      if (before === next) before = !next;
    \\      else if ((node = next ? this.following(node) : this.preceding(node)) === null) return null;
    \\    } while (this.judge(node) !== 1);
    \\    this.pointerBeforeReferenceNode = before;
    \\    return this.referenceNode = node;
    \\  }
    \\  nextNode() { return this.traverse(true); }
    \\  previousNode() { return this.traverse(false); }
    \\  // The pre-removing steps, for a node that is about to go.
    \\  goes(node) {
    \\    if (!node.contains(this.referenceNode) || node.contains(this.root)) return;
    \\    if (this.pointerBeforeReferenceNode) {
    \\      let at = node;
    \\      while (at !== this.root && !at.nextSibling) at = at.parentNode;
    \\      if (at !== this.root) { this.referenceNode = at.nextSibling; return; }
    \\      this.pointerBeforeReferenceNode = false;
    \\    }
    \\    this.referenceNode = this.preceding(node);
    \\  }
    \\};
    \\// One random run: 'ok', or where the iterator and the algorithms part.
    \\globalThis.run = (seed, filtered) => {
    \\  let state = seed * 2654435761 >>> 0 || 1;
    \\  const random = (below) => { state ^= state << 13; state ^= state >>> 17; state ^= state << 5; return (state >>> 0) % below; };
    \\  const tops = [document.body.appendChild(document.createElement('div')), document.createElement('div'), document.createDocumentFragment()];
    \\  const make = () => [() => document.createElement('b'), () => document.createElement('i'), () => document.createTextNode('x'), () => document.createComment('c'), () => document.createProcessingInstruction('pi', '')][random(5)]();
    \\  const nodes = [...tops];
    \\  const parents = () => nodes.filter((node) => node.nodeType === 1 || node.nodeType === 11);
    \\  while (nodes.length < 50) {
    \\    const all = parents(), parent = all[random(all.length)], node = make();
    \\    parent.insertBefore(node, parent.childNodes[random(parent.childNodes.length + 1)] || null);
    \\    nodes.push(node);
    \\  }
    \\  const mark = new Map(nodes.map((node) => [node, 1 + random(3)]));
    \\  const pairs = [0, 1, 2].map(() => {
    \\    const root = random(3) ? tops[random(3)] : nodes[random(nodes.length)], filter = !filtered ? null : random(3) === 0 ? () => 1 : (node) => mark.get(node) || 3;
    \\    const show = random(2) ? 0xFFFFFFFF : [1, 4, 128, 1 | 4, 1 | 64 | 1024, 0][random(6)];
    \\    return [document.createNodeIterator(root, show, random(2) ? filter : filter && { acceptNode: filter }), new Spec(root, show, filter)];
    \\  });
    \\  const said = [];
    \\  for (let i = 0; i < 500; i++) {
    \\    if (random(8) === 0) {
    \\      const node = nodes[3 + random(nodes.length - 3)], all = parents(), parent = all[random(all.length)], stays = random(3) === 0;
    \\      if (stays || !node.contains(parent)) {
    \\        if (node.parentNode) for (const [, spec] of pairs) spec.goes(node);
    \\        if (stays) node.remove(); else parent.insertBefore(node, parent.firstChild === node ? null : parent.firstChild);
    \\        said.push('change');
    \\      }
    \\    }
    \\    const [iterator, spec] = pairs[random(3)], step = random(5) < 3 === (i % 100 < 60) ? 'nextNode' : 'previousNode';
    \\    const got = iterator[step](), wanted = spec[step]();
    \\    said.push(step);
    \\    for (const [one, its] of pairs) if (one.referenceNode !== its.referenceNode || one.pointerBeforeReferenceNode !== its.pointerBeforeReferenceNode || got !== wanted)
    \\      return 'seed ' + seed + ', step ' + i + ': ' + said.slice(-6) + ' gave ' + (got && got.nodeName) + ' for ' + (wanted && wanted.nodeName) + ', at ' + one.referenceNode.nodeName + ' for ' + its.referenceNode.nodeName;
    \\  }
    \\  tops[0].remove();
    \\  return 'ok';
    \\};
    \\globalThis.runs = (from, to, filtered) => { for (let seed = from; seed < to; seed++) { const said = run(seed, filtered); if (said !== 'ok') return said; } return 'ok'; };
    \\'ok'
;

test "random runs of a NodeIterator step as DOM's algorithms do, answered directly, generically and through a filter" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(reference);
    try fixture.expectOk("runs(1, 41, false)");
    try fixture.collect();
    try fixture.expectOk("runs(41, 61, true)");
    const generic = dom.node_steps.overrideDirectForTest(false);
    defer generic.restore();
    try fixture.expectOk("runs(1, 21, false)");
    try fixture.expectOk("runs(41, 51, true)");
}

test "a NodeIterator's step with no filter is one direct call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.iterator = document.createNodeIterator(el); globalThis.asked = document.createNodeIterator(el, 0xFFFFFFFF, () => 1); 'ok'");
    // `el` holds `span`, a text and `b`; `span` a text.
    const steps = "if (iterator.nextNode() === el) k++; if (iterator.nextNode() === span) k++; if (iterator.nextNode() === text) k++; " ++
        "if (iterator.previousNode() === text) k++; if (iterator.previousNode() === span) k++; if (iterator.previousNode() === el) k++; if (iterator.previousNode() === null) k++;";
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("(() => { let k = 0; " ++ steps ++ " return k === 7 ? 'ok' : 'k=' + k; })()");
    try testing.expectEqual(7, try fixture.counter("direct_member_calls") - before);
    const asked = try fixture.counter("direct_member_calls");
    try fixture.expectOk("asked.nextNode() === el && asked.nextNode() === span ? 'ok' : 'no'");
    try testing.expectEqual(asked, try fixture.counter("direct_member_calls"));
}

test "a NodeIterator goes over nodes no script has seen, and keeps the one it is at" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.host = document.body.appendChild(document.createElement('div'));
        \\host.innerHTML = '<ul>' + '<li>a<b>b</b><!--c--></li>'.repeat(50) + '</ul>';
        \\globalThis.iterator = document.createNodeIterator(host.firstChild, 1);
        \\const names = [];
        \\for (let node; node = iterator.nextNode();) names.push(node.nodeName);
        \\names.join() === ['UL', ...Array(50).fill(['LI', 'B']).flat()].join() ? 'ok' : names.join()
    );
    // The list leaves the document; the iterator's root keeps it, and nothing else names a node of it.
    try fixture.expectOk("iterator.referenceNode.id = 'kept'; host.remove(); host.innerHTML = ''; host = null; 'ok'");
    try fixture.collect();
    try fixture.expectOk("iterator.referenceNode.id === 'kept' && iterator.nextNode() === null && iterator.previousNode().id === 'kept' && iterator.previousNode().nodeName === 'LI' && iterator.root.childNodes.length === 50 ? 'ok' : iterator.referenceNode.nodeName");
}
