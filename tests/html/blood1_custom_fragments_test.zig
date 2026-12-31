//! Markup with custom elements in it, set as a fragment, is the fast fragment parser's (src/html/parser/fast_fragment.zig), and what a page
//! sees of it is what the full parser gives: the constructors and the reactions in their order, the registry of a shadow root, the
//! elements that have no definition yet. Each case runs twice, the second time with a comment at its end, which the full parser alone takes.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const holders = @import("refcount_holders_helpers.zig");

const setup =
    \\globalThis.log = [];
    \\class Base extends HTMLElement {
    \\  static observedAttributes = ['a', 'id'];
    \\  constructor() { super(); log.push('new ' + this.localName + '[' + (this.getAttribute('a') ?? '') + '] ' + this.isConnected + ' ' + this.childNodes.length + ' ' + (this.parentNode?.nodeName ?? 'none')); }
    \\  connectedCallback() { log.push('in ' + this.localName + ' ' + this.childNodes.length); }
    \\  disconnectedCallback() { log.push('out ' + this.localName); }
    \\  attributeChangedCallback(name, was, is) { log.push(name + '=' + is + ' was ' + was); }
    \\}
    \\customElements.define('x-one', class extends Base {});
    \\customElements.define('x-two', class extends Base {});
    \\customElements.define('x-throws', class extends HTMLElement { constructor() { super(); log.push('throws'); throw new Error('no'); } });
    \\customElements.define('x-built', class extends HTMLButtonElement {}, { extends: 'button' });
    \\addEventListener('error', (e) => { log.push('error ' + e.message); e.preventDefault(); });
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\globalThis.shadow = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' });
    \\globalThis.loose = document.createElement('div');
    \\globalThis.markups = [
    \\  '<x-one></x-one>',
    \\  '<x-one a=1 id=i>t<x-two a="2">u</x-two></x-one><p>v <x-two></x-two></p>',
    \\  '<div><x-one><x-throws></x-throws><x-later a=1></x-later></x-one></div>',
    \\  '<x-throws a=1><x-one></x-one></x-throws>',
    \\  '<x-later><x-later>w</x-later></x-later><font-face>f</font-face>',
    \\  '<x-built></x-built><ul><li><x-one></x-one></li></ul>',
    \\];
    \\globalThis.ways = {
    \\  innerHTML: (m) => { host.innerHTML = m; return host; },
    \\  'innerHTML of a loose one': (m) => { loose.innerHTML = m; return loose; },
    \\  'innerHTML of a shadow root': (m) => { shadow.innerHTML = m; return shadow; },
    \\  'insertAdjacentHTML': (m) => { host.textContent = ''; host.insertAdjacentHTML('afterbegin', m); return host; },
    \\  outerHTML: (m) => { host.innerHTML = '<b></b>'; host.firstChild.outerHTML = m; return host; },
    \\  setHTMLUnsafe: (m) => { host.setHTMLUnsafe(m); return host; },
    \\  createContextualFragment: (m) => { const r = document.createRange(); r.selectNode(host); const f = r.createContextualFragment(m); log.push('made'); host.replaceChildren(f); return host; },
    \\  'the content of a template': (m) => { const t = document.createElement('template'); t.innerHTML = m; log.push('kept'); host.replaceChildren(document.importNode(t.content, true)); return host; },
    \\};
    \\globalThis.told = (node) => node.nodeName + (node.constructor.name || 'a class') + (node.matches ? node.matches(':defined') : '') + '(' + [...node.childNodes].map(told).join() + ')';
;

fn sameAsTheFullParser() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run(
        \\for (const [name, way] of Object.entries(ways)) for (const m of markups) {
        \\  const both = [m, m + '<!--c-->'].map((text) => {
        \\    host.replaceChildren(); loose.replaceChildren(); shadow.replaceChildren(); log = [];
        \\    const at = way(text), said = log.join('\n');
        \\    if (at.lastChild.nodeType === 8) at.lastChild.remove();
        \\    return said + '\n' + told(at) + '\n' + at.innerHTML;
        \\  });
        \\  if (both[0] !== both[1]) throw new Error(name + ' of ' + m + '\n--- one\n' + both[0] + '\n--- the full parser\n' + both[1]);
        \\}
    );
    // Those that had no definition have it when it comes.
    try page.run(
        \\host.innerHTML = '<x-later a=1><x-later>w</x-later></x-later>'; log = [];
        \\customElements.define('x-later', class extends Base {});
        \\const want = 'new x-later[1] true 1 SECTION|a=1 was null|in x-later 1|new x-later[] true 1 X-LATER|in x-later 1';
        \\if (log.join('|') !== want) throw new Error(log.join('|'));
    );
}

test "blood1 custom fragments: the elements, their reactions and their order are the full parser's in every place that takes markup" {
    try helpers.onFreshThread(sameAsTheFullParser);
}

fn scopedRegistry() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup ++
        \\
        \\const registry = new CustomElementRegistry();
        \\registry.define('x-one', class extends HTMLElement { constructor() { super(); log.push('scoped'); } });
        \\const own = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open', customElementRegistry: registry });
        \\for (const end of ['', '<!--c-->']) {
        \\  log = [];
        \\  own.innerHTML = '<p><x-one></x-one></p><x-two></x-two>' + end;
        \\  if (log.join() !== 'scoped') throw new Error('a shadow root of its own registry: ' + log.join());
        \\  own.firstChild.innerHTML = '<x-one></x-one>' + end;
        \\  if (log.join() !== 'scoped,scoped') throw new Error('an element in it: ' + log.join());
        \\}
    );
}

test "blood1 custom fragments: an element of a shadow root with a registry of its own is that registry's" {
    try helpers.onFreshThread(scopedRegistry);
}

/// Random markup of defined, undefined and later defined custom elements, with constructors and reactions that insert, move, remove and
/// throw, among templates, foreign content and what the tree builder repairs. The full parser's run has a comment before it all, which
/// the fast parser refuses, and which is taken away before the two are compared.
fn randomMarkup() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup ++
        \\
        \\const acting = (name, ctor, connected) => customElements.define(name, class extends HTMLElement {
        \\  static observedAttributes = ['a', 'id', 'class'];
        \\  constructor() { super(); log.push('new ' + name + ' ' + this.getAttribute('a') + ' in ' + this.parentNode?.nodeName); ctor?.call(this); }
        \\  connectedCallback() { log.push('in ' + name + ' ' + this.childNodes.length); connected?.call(this); }
        \\  disconnectedCallback() { log.push('out ' + name); }
        \\  attributeChangedCallback(n, was, is) { log.push(name + '.' + n + '=' + is + ' ' + this.isConnected); }
        \\});
        \\acting('x-adds', function () { if (this.childNodes.length < 3) this.append('added', document.createElement('x-two')); });
        \\acting('x-goes', function () { this.remove(); });
        \\acting('x-moves', function () { this.parentNode?.append(this); });
        \\acting('x-clears', function () { if (this.parentNode && this.parentNode !== host) this.nextSibling?.remove(); });
        \\acting('x-fails', function () { throw new TypeError('it fails'); });
        \\acting('x-in-adds', null, function () { if (this.childNodes.length < 3) this.insertAdjacentHTML('beforeend', '<x-one a=n></x-one>'); });
        \\acting('x-in-goes', null, function () { this.remove(); });
        \\acting('x-sets', function () { this.setAttribute('class', 'set'); }, function () { this.id = 'in'; });
        \\// A shadow root whose registry has some of the names, for other classes, and not the others.
        \\const registry = new CustomElementRegistry(), own = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open', customElementRegistry: registry });
        \\for (const name of ['x-one', 'x-adds', 'x-in-goes']) registry.define(name, class extends HTMLElement {
        \\  static observedAttributes = ['a'];
        \\  constructor() { super(); log.push('own ' + name + ' ' + this.getAttribute('a')); if (name === 'x-adds' && this.childNodes.length < 3) this.append('own'); }
        \\  connectedCallback() { log.push('own in ' + name); if (name === 'x-in-goes') this.remove(); }
        \\  attributeChangedCallback(n, was, is) { log.push('own ' + n + '=' + is); }
        \\});
        \\ways['innerHTML of a shadow root with a registry of its own'] = (m) => { own.innerHTML = m; return own; };
        \\ways['setHTMLUnsafe of a shadow root'] = (m) => { shadow.setHTMLUnsafe(m); return shadow; };
        \\let seed = 0x5eed2420;
        \\const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\const some = (list) => list[next(list.length)];
        \\const names = ['x-one', 'x-two', 'x-throws', 'x-adds', 'x-goes', 'x-moves', 'x-clears', 'x-fails', 'x-in-adds', 'x-in-goes', 'x-sets', 'x-none', 'x-late', 'font-face', 'div', 'p', 'span', 'b', 'ul', 'li', 'button'];
        \\const rare = ['template', 'svg', 'math', 'table', 'select', 'X-ONE', 'svg><x-one', 'math><mi><x-two', 'template><x-one'];
        \\const attributes = ['', '', '', ' a=1', ' id="i"', ' class="c d"', ' a="x&amp;y" id=z', ' is=x-one'];
        \\const made = (depth) => {
        \\  let text = '';
        \\  for (let i = 1 + next(3); i > 0; i--) {
        \\    if (next(4) === 0) { text += some(['t', ' ', '&lt;', 'two words']); continue; }
        \\    const name = next(14) === 0 ? some(rare) : some(names);
        \\    text += '<' + name + (name.includes('>') ? '' : some(attributes)) + '>' + (depth < 4 ? made(depth + 1) : '');
        \\    if (next(30) !== 0) text += '</' + name.split('<').at(-1) + '>';
        \\  }
        \\  return text;
        \\};
        \\const ofShadows = (node) => [...node.childNodes].map((n) => n.outerHTML ?? n.data).join();
        \\globalThis.round = (count) => {
        \\  let reacted = 0;
        \\  for (let i = 0; i < count; i++) {
        \\    const m = made(0), [name, way] = some(Object.entries(ways));
        \\    const both = [m, '<!--c-->' + m].map((text) => {
        \\      host.replaceChildren(); loose.replaceChildren(); shadow.replaceChildren(); own.replaceChildren(); log = [];
        \\      const at = way(text), said = log.join('\n');
        \\      reacted += log.length;
        \\      const comment = [...at.childNodes].find((n) => n.nodeType === 8 && n.data === 'c');
        \\      comment?.remove();
        \\      return said + '\n' + told(at) + '\n' + ofShadows(at);
        \\    });
        \\    if (both[0] !== both[1]) throw new Error(name + ' of ' + m + '\n--- one\n' + both[0] + '\n--- the full parser\n' + both[1]);
        \\  }
        \\  if (reacted < 4 * count) throw new Error('hardly any reaction: ' + reacted);
        \\};
        \\round(1500);
        \\// The name that comes later: what was made of it before is upgraded, in tree order.
        \\host.innerHTML = '<x-late a=1></x-late><p><x-late id=q><x-late></x-late></x-late></p>'; log = [];
        \\customElements.define('x-late', class extends Base {});
        \\if (log.filter((l) => l.startsWith('new x-late')).length !== 3) throw new Error(log.join('|'));
        \\round(1500);
    );
}

test "blood1 custom fragments: over random markup the constructors, the reactions and the tree are the full parser's" {
    try helpers.onFreshThread(randomMarkup);
}

/// Trees that wait were dropped before a constructor began that runs now, so none of them was made inside it. Each return into such a
/// constructor looked at sixty-four of them all the same: a tenth of what an element of a page's own class cost that markup made.
fn aConstructorLooksForNoTreeThatWasDroppedBefore() !void {
    const page = try holders.Page.open();
    defer page.close();
    const queue = holders.engine.deferredTeardownOf(page.browser.getAgent() orelse return error.NoAgent) orelse return error.NoQueue;
    try page.run(
        \\// (Five thousand trees that this script makes, and a later task drops: they wait until that is over.)
        \\const old = document.body.appendChild(document.createElement('div')); old.innerHTML = '<i></i>'.repeat(5000);
        \\globalThis.made = 0;
        \\customElements.define('x-made', class extends HTMLElement { constructor() { super(); made++; } });
        \\const box = document.body.appendChild(document.createElement('div')), markup = '<x-made></x-made>'.repeat(20);
        \\setTimeout(() => { const all = document.createRange(); all.selectNodeContents(old); all.deleteContents(); for (let i = 0; i < 100; i++) box.innerHTML = markup; globalThis.over = true; });
    );
    const before = queue.probe.fresh_looks;
    _ = try page.browser.runEventLoopBlocking(200);
    const looks = queue.probe.fresh_looks - before;
    try page.run("if (!over || made !== 2000) throw new Error('made ' + globalThis.made);");
    errdefer std.debug.print("{d} looks at trees that wait, for 2,000 constructors ({d} trees queued)\n", .{ looks, queue.queued_total });
    // (None at all would say that none waited.)
    try std.testing.expect(looks > 0 and looks < 5 * 2000);
}

test "blood1 custom fragments: a constructor that markup runs looks at no tree that was dropped before it began" {
    try helpers.onFreshThread(aConstructorLooksForNoTreeThatWasDroppedBefore);
}
