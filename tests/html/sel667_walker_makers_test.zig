//! `document.createTreeWalker(root, whatToShow)` and `createNodeIterator(root, whatToShow)` make their answer as a direct member does:
//! nothing of either runs script unless the page gives a filter (GitHub #785). A call the direct member does not answer - a filter,
//! a number that is none yet, a root that is no node - is the generic callback's, with the same result or the same exception.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<p>one <b>two</b> <i>three</i></p><!--four--><ul><li>five</li></ul>';
    \\globalThis.p = document.body.firstChild;
    \\globalThis.walk = (w) => { const names = []; let node; while ((node = w.nextNode())) names.push(node.nodeName + (node.data ? '=' + node.data : '')); return names.join(','); };
    \\globalThis.makers = ['createTreeWalker', 'createNodeIterator'];
    \\'ok'
;

test "a walker with no filter is made by a direct member, whatever it shows" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The interface's first wrapper in a realm is made the long way, by either path.
    try fixture.expectOk("for (const make of makers) for (let i = 0; i < 3; i++) document[make](p, 4); 'ok'");
    if (bind621_page.counts) {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(
            \\(() => {
            \\  for (let i = 0; i < 50; i++) { document.createTreeWalker(p); document.createNodeIterator(p, 4); document.createTreeWalker(p, NodeFilter.SHOW_ALL); document.createNodeIterator(p, 1, null); document.createTreeWalker(p, undefined, undefined); }
            \\  return 'ok';
            \\})()
        );
        // The callers' own reads of `document` are V8's.
        try std.testing.expect(try fixture.counter("direct_member_calls") - before >= 250);
    }
    try fixture.expectOk(
        \\(() => {
        \\  for (const make of makers) {
        \\    const own = make === 'createNodeIterator' ? ['P', 'B', 'I'] : ['B', 'I'];
        \\    for (const [args, shows, names] of [
        \\      [[p], 0xFFFFFFFF, null], [[p, 1], 1, own], [[p, 4], 4, ['#text=one ', '#text=two', '#text= ', '#text=three']], [[p, 5, null], 5, null], [[p, undefined], 0xFFFFFFFF, null], [[p, 0xFFFFFFFF], 0xFFFFFFFF, null],
        \\      [[p, 0], 0, []], [[p, -1], 0xFFFFFFFF, null], [[p, 1.9], 1, own], [[p, '1'], 1, own], [[p, { valueOf: () => 1 }], 1, own], [[p, true], 1, own], [[p, null], 0, []], [[p, 2 ** 32 + 1], 1, own], [[p, NaN], 0, []], [[p, 1, undefined, 'more'], 1, own],
        \\    ]) {
        \\      for (let i = 0; i < 2; i++) {
        \\        const w = document[make](...args);
        \\        if (w.whatToShow !== shows || w.root !== p || w.filter !== null) return make + ' ' + args + ': ' + w.whatToShow + ' ' + w.filter;
        \\        if (Object.getPrototypeOf(w) !== (make === 'createNodeIterator' ? NodeIterator : TreeWalker).prototype) return make + ' ' + args + ': its prototype';
        \\        if ((w.currentNode || w.referenceNode) !== p || w.pointerBeforeReferenceNode === false) return make + ' ' + args + ': where it stands';
        \\        const said = walk(w);
        \\        if (names && said !== names.join()) return make + ' ' + args + ': ' + said;
        \\      }
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "what a direct member does not make, the generic callback makes or refuses" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const other = document.implementation.createHTMLDocument('x'), loose = document.createElement('div');
        \\  loose.append('a', document.createElement('b'));
        \\  for (const make of makers) {
        \\    // A filter, as a function and as an object.
        \\    const only = (node) => node.nodeName === 'I' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
        \\    for (const filter of [only, { acceptNode: only }]) { const w = document[make](p, 1, filter); if (w.filter !== filter || walk(w) !== 'I') return make + ' with a filter'; }
        \\    // Any node may be the root: one of another document, one in none, a document, a text.
        \\    for (const [root, wanted] of [[loose, make === 'createNodeIterator' ? 'DIV,#text=a,B' : '#text=a,B'], [other.body, make === 'createNodeIterator' ? 'BODY' : ''], [p.firstChild, make === 'createNodeIterator' ? '#text=one ' : '']]) {
        \\      const w = document[make](root); if (w.root !== root || walk(w) !== wanted) return make + ' of ' + root.nodeName + ': ' + walk(document[make](root));
        \\    }
        \\    if (walk(document[make](document, 1)).split(',').length < 6) return make + ' of the document';
        \\    // And what is no node, or no document, throws.
        \\    for (const bad of [[], [null], [undefined], [{}], ['p'], [window]]) { try { document[make](...bad); return make + ' of ' + bad; } catch (e) { if (!(e instanceof TypeError)) return make + ' threw ' + e; } }
        \\    try { document[make].call(p, p); return make + ' of an element'; } catch (e) { if (!(e instanceof TypeError)) return make + ' threw ' + e; }
        \\    try { document[make](p, Symbol()); return make + ' with a symbol'; } catch (e) { if (!(e instanceof TypeError)) return make + ' threw ' + e; }
        \\    const w = other[make](p, 1); if (walk(w) !== walk(document[make](p, 1))) return make + ' by another document';
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an iterator that a direct member made is told of what leaves its tree, and one that is dropped is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const all = [];
        \\  for (let i = 0; i < 40; i++) { const it = document.createNodeIterator(document.body, 1); for (let k = 0; k < 3; k++) it.nextNode(); all.push(it); document.createTreeWalker(document.body); }
        \\  // BODY, P, B: the reference is B.
        \\  if (all.some((it) => it.referenceNode.nodeName !== 'B')) return 'where they stand';
        \\  p.querySelector('b').remove();
        \\  if (all.some((it) => it.referenceNode.nodeName !== '#text' || it.referenceNode.data !== 'one ' || it.pointerBeforeReferenceNode)) return 'after its removal: ' + all[0].referenceNode.nodeName;
        \\  if (all.some((it) => it.nextNode().nodeName !== 'I')) return 'the next one';
        \\  p.remove();
        \\  if (all.some((it) => it.referenceNode !== document.body || it.pointerBeforeReferenceNode)) return 'after the paragraph: ' + all[0].referenceNode.nodeName;
        \\  // The root goes with its whole tree, and the iterators stay where they are.
        \\  const own = document.createNodeIterator(document.querySelector('ul'), 1);
        \\  own.nextNode(); own.nextNode();
        \\  own.root.remove();
        \\  return own.referenceNode.nodeName === 'LI' ? 'ok' : 'after the root: ' + own.referenceNode.nodeName;
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("(() => { document.body.append(document.createElement('hr')); const it = document.createNodeIterator(document.body, 1); it.nextNode(); const gone = it.nextNode(), before = gone.previousSibling ?? document.body; gone.remove(); return it.referenceNode === before && !before.firstElementChild ? 'ok' : it.referenceNode.nodeName; })()");
}
