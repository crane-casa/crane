//! ins653 (GitHub #1104): an element of a name that HTML does not define, and for which nobody has defined a custom element, is made, copied and
//! ended as any element is. Angular makes the host of every component so (`<app-item>`), and a page whose element classes load after its markup
//! has nothing else: 9,600 instructions of `document.createElement('app-item')`, where a span took 1,200.
//!
//! - `createElement` makes it as the document's last one of the name was (dom.prepared_elements), `cloneNode` and `importNode` make it from its
//!   source (dom.node_copy), and it ends the plain way (dom.plain_teardown);
//! - it is what "create an element" makes by its steps (DOM 4.9 step 6): an HTMLElement whose state is "undefined" for a valid custom element
//!   name, an HTMLUnknownElement for any other;
//! - what a document keeps for a name ends with the name's definition, wherever `define()` comes between the elements that are made, copied and
//!   inserted, and with the document's registry; the elements of a scoped registry, and one that has an `is` value, are nobody's pattern;
//! - a page that makes a new name each time keeps no more than some of them.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

/// Of a hundred calls: a collection or the report of the DOM's bytes may be owed at one, which the generic callback pays.
const nearly_all = 95;

const things =
    \\globalThis.tenOf = (tag) => { const d = doc.createElement('div'); for (let i = 0; i < 10; i++) d.append(doc.createElement(tag), 'x'); return d; };
    \\globalThis.hosts = tenOf('app-item'); globalThis.odd = tenOf('foo'); globalThis.one = hosts.firstChild;
    \\globalThis.stencil = doc.createElement('template'); stencil.innerHTML = '<app-item>x</app-item>'.repeat(10) + '<foo></foo>';
    \\'ok'
;

/// Each makes something that nobody keeps.
const direct = [_][]const u8{
    "doc.createElement('app-item').localName === 'app-item'",
    "doc.createElement('foo').localName === 'foo'",
    "one.cloneNode().localName === 'app-item'",
    "hosts.cloneNode(true).childNodes.length === 20",
    "odd.cloneNode(true).childNodes.length === 20",
    "doc.importNode(stencil.content, true).childNodes.length === 11",
};

test "one of a name that nobody defined is made, copied and ended as any element is" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(things);
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    var failed = false;
    inline for (direct) |expression| {
        // The first of a kind goes by the steps.
        try fixture.expectOk(expression ++ " && " ++ expression ++ " ? 'ok' : 'no'");
        try fixture.collect();
        const books = queue.books;
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ expression ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        try fixture.collect();
        try fixture.expectOk("'ok'");
        const freed = queue.books.freed_nodes - books.freed_nodes;
        const plain = queue.books.freed_plain - books.freed_plain;
        if (entered > 100 - nearly_all or freed < nearly_all or plain != freed) {
            std.debug.print("{d} calls in the bracket, {d} nodes freed and {d} of them the plain way: {s}\n", .{ entered, freed, plain, expression });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

const facts =
    \\globalThis.kind = (e) => Object.prototype.toString.call(e).slice(8, -1);
    \\// (XML has no markup for a local name with a colon.)
    \\globalThis.marked = (e) => { try { return e.outerHTML; } catch (error) { return error.name; } };
    \\globalThis.facts = (e, d) => [kind(e), e.constructor.name, e.namespaceURI, e.prefix, e.localName, e.tagName, e.nodeName, e.nodeType, e.ownerDocument === d, e.isConnected, e.parentNode, e.childNodes.length, e.attributes.length,
    \\  e.shadowRoot, e.customElementRegistry === d.customElementRegistry, e.matches(':defined'), e.getRootNode() === e, marked(e), Object.keys(e).length, e.tabIndex, e.hidden, e.id].join('|');
    \\globalThis.nameOf = (f) => { try { f(); return 'nothing'; } catch (e) { return e.name; } };
    \\globalThis.odds = ['app-item', 'foo', 'x-', 'x-é', 'y--z', 'x-1.2_3', 'font-face', 'annotation-xml', 'missing-glyph', 'h7', 'svg', 'math', 'path', 'clippath', 'x:y', 'image', 'blink', 'nobr2', 'a1', 'x-' + 'long'.repeat(20)];
    \\'ok'
;

test "each is what the steps make of its name, in every kind of document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(facts);
    try fixture.expectOk(
        \\globalThis.inert = document.implementation.createHTMLDocument(''); globalThis.other = document.body.appendChild(document.createElement('iframe')).contentDocument;
        \\globalThis.xml = new DOMParser().parseFromString('<r/>', 'application/xml'); globalThis.xhtml = document.implementation.createDocument('http://www.w3.org/1999/xhtml', 'html');
        \\globalThis.compare = (d) => { const bad = [], say = (e) => facts(e, d);
        \\  for (const name of odds) {
        \\    // With options the call is the steps'.
        \\    const want = say(d.createElement(name, {})), made = [0, 1, 2].map(() => d.createElement(name));
        \\    if (new Set(made).size !== 3) bad.push(name + ' is one object');
        \\    made[1].setAttribute('id', 'x'); made[1].append('text'); made[1].expando = 1;
        \\    for (const e of [made[0], made[2], d.createElement(name), made[0].cloneNode(), made[2].cloneNode(true), d.importNode(made[0])]) if (say(e) !== want) bad.push(name + ': ' + say(e) + ' and not ' + want);
        \\    const copy = made[1].cloneNode(true);
        \\    if (marked(copy) !== marked(made[1]) || copy.firstChild === made[1].firstChild || copy.expando) bad.push('a copy of ' + name + ': ' + marked(copy));
        \\  }
        \\  return bad.length ? bad.slice(0, 5).join('\n') : 'ok'; };
        \\'ok'
    );
    inline for (.{ "document", "inert", "other", "xml", "xhtml" }) |document| try fixture.expectOk("compare(" ++ document ++ ")");
    // The same name in capitals is another call's text and the same name; made by createElementNS it is another name, and no createElement's pattern.
    try fixture.expectOk(
        \\(() => { const html = 'http://www.w3.org/1999/xhtml', bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\for (let i = 0; i < 3; i++) {
        \\  is('capitals', facts(document.createElement('APP-Item'), document), facts(document.createElement('app-item', {}), document));
        \\  is('a name with capitals', document.createElementNS(html, 'APP-Item').localName + document.createElementNS(html, 'APP-Item').constructor.name, 'APP-ItemHTMLUnknownElement');
        \\  is('a cut string', document.createElement('<app-item>'.slice(1, -1)).localName, 'app-item'); is('an object', document.createElement({ toString: () => 'app-item' }).localName, 'app-item');
        \\  is('with a prefix', document.createElementNS(html, 'p:app-item').tagName, 'P:APP-ITEM');
        \\  for (const name of ['1x', '-x', 'a b', 'a>b', '', 'a/b']) is(name, nameOf(() => document.createElement(name)), 'InvalidCharacterError');
        \\} return bad.length ? bad.join('\n') : 'ok'; })()
    );
}

/// What `is(what, got, want)` found wrong, and names nobody used yet.
const helpers =
    \\globalThis.wrong = []; globalThis.is = (what, got, want) => { if (got !== want) wrong.push(what + ': [' + got + '], not [' + want + ']'); };
    \\globalThis.count = 0; globalThis.fresh = () => 'y-' + count++;
    \\globalThis.say = (e) => [e.constructor.name, e.localName, e.matches(':defined'), e.made ?? 'nothing'].join();
    \\globalThis.times = (f) => [f(), f(), f()].map(say).join(' '); globalThis.thrice = (s) => [s, s, s].join(' ');
    \\globalThis.bare = (n) => `HTMLElement,${n},false,nothing`; globalThis.of = (mark, n) => `${mark},${n},true,${mark}`;
    \\globalThis.answer = () => wrong.length ? wrong.splice(0).join('\n') : 'ok';
    \\'ok'
;

test "define() ends what a document keeps for the name, and an element from before is upgraded where it stands" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), early = [0, 1, 2].map(() => doc.createElement(n)), tree = doc.createElement('div');
        \\  tree.append(early[0]); early[0].append(early[1]);
        \\  const shown = tree.cloneNode(true), loose = tree.cloneNode(true), both = (t) => [t.firstChild, t.firstChild.firstChild].map(say).join(' ');
        \\  is('before', times(() => doc.createElement(n)), thrice(bare(n)));
        \\  is('a copy before', both(loose), bare(n) + ' ' + bare(n));
        \\  doc.body.append(shown);
        \\  is('in the page before', both(shown), bare(n) + ' ' + bare(n));
        \\  class C extends HTMLElement { made = 'C'; }
        \\  customElements.define(n, C);
        \\  const made = of('C', n), two = made + ' ' + made;
        \\  is('after', times(() => doc.createElement(n)), thrice(made));
        \\  is('what stood in the page', both(shown), two);
        \\  is('what stood alone', say(early[2]) + ' ' + both(loose), [bare(n), bare(n), bare(n)].join(' '));
        \\  // "Clone a node" creates each, and the definition is there now.
        \\  is('a copy of one from before', times(() => early[2].cloneNode()), thrice(made));
        \\  is('of a tree of them', both(loose.cloneNode(true)), two);
        \\  is('imported', say(doc.importNode(early[2])), made);
        \\  doc.body.append(loose);
        \\  is('put into the page', both(loose), two);
        \\  customElements.upgrade(early[2]);
        \\  is('upgraded', say(early[2]), made);
        \\  shown.remove(); loose.remove();
        \\  is('another name', times(() => doc.createElement(n + 'x')), thrice(bare(n + 'x')));
        \\  return answer();
        \\})()
    );
    // A definition between two clones of one template, whose second asks nothing again that the first asked.
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), m = fresh(), t = doc.createElement('template'); t.innerHTML = `<p><${n}></${n}><${m}></${m}></p>`;
        \\  const copy = () => doc.importNode(t.content, true).firstChild, both = (p) => [...p.children].map(say).join(' ');
        \\  is('imported', [copy(), copy()].map(both).join(' '), [bare(n), bare(m), bare(n), bare(m)].join(' '));
        \\  customElements.define(m, class D extends HTMLElement { made = 'D'; });
        \\  is('one is defined', [copy(), copy()].map(both).join(' '), [bare(n), of('D', m), bare(n), of('D', m)].join(' '));
        \\  customElements.define(n, class E extends HTMLElement { made = 'E'; });
        \\  is('both are', [copy(), copy()].map(both).join(' '), [of('E', n), of('D', m), of('E', n), of('D', m)].join(' '));
        \\  // The document of templates' contents has no registry.
        \\  is('copied where it is', both(t.content.cloneNode(true).firstChild), bare(n) + ' ' + bare(m));
        \\  is('made there', times(() => t.content.ownerDocument.createElement(n)), thrice(bare(n)));
        \\  is('and in the page', times(() => doc.createElement(n)), thrice(of('E', n)));
        \\  return answer();
        \\})()
    );
    // define() from a class that a createElement runs, and from the getter that define() asks: the call that is under way makes what it is to.
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), m = fresh(); is('before', times(() => doc.createElement(m)), thrice(bare(m)));
        \\  let first = true;
        \\  customElements.define(n, class F extends HTMLElement { constructor() { super(); this.made = 'F'; if (first) { first = false; customElements.define(m, class G extends HTMLElement { made = 'G'; }); } } });
        \\  is('the outer', times(() => doc.createElement(n)), thrice(of('F', n))); is('the inner', times(() => doc.createElement(m)), thrice(of('G', m)));
        \\  const k = fresh(); is('before', times(() => doc.createElement(k)), thrice(bare(k)));
        \\  class H extends HTMLElement { made = 'H'; static get observedAttributes() { is('while it is defined', times(() => doc.createElement(k)), thrice(bare(k))); return []; } attributeChangedCallback() {} }
        \\  customElements.define(k, H); is('defined', times(() => doc.createElement(k)), thrice(of('H', k)));
        \\  // One that is refused defines nothing.
        \\  const j = fresh(); is('before', times(() => doc.createElement(j)), thrice(bare(j)));
        \\  try { customElements.define(j, H); is('a class twice', 'taken', 'refused'); } catch { } is('not defined', times(() => doc.createElement(j)), thrice(bare(j)));
        \\  return answer();
        \\})()
    );
}

test "the elements of a scoped registry, of another document's, and with an is value are nobody's pattern" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(helpers);
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), S = new CustomElementRegistry(), inS = () => doc.createElement(n, { customElementRegistry: S }), whose = (f) => [f(), f(), f()].map((e) => e.customElementRegistry === S ? 'S' : e.customElementRegistry === customElements ? 'page' : String(e.customElementRegistry)).join();
        \\  is('in the page', times(() => doc.createElement(n)), thrice(bare(n))); is('of a scoped registry', times(inS), thrice(bare(n)));
        \\  is('whose they are', [whose(() => doc.createElement(n)), whose(inS), whose(() => doc.createElement(n))].join(' '), 'page,page,page S,S,S page,page,page');
        \\  const root = doc.createElement('div').attachShadow({ mode: 'open', customElementRegistry: S }); root.innerHTML = `<${n}></${n}>`;
        \\  is('in its shadow root', whose(() => root.firstChild), 'S,S,S'); is('copied', whose(() => root.firstChild.cloneNode()), 'S,S,S'); is('imported', whose(() => doc.importNode(root.firstChild)), 'S,S,S');
        \\  is('an element of the page, there', (root.append(doc.createElement(n)), whose(() => root.lastChild)), 'page,page,page');
        \\  S.define(n, class T extends HTMLElement { made = 'T'; });
        \\  is('defined there', times(inS), thrice(of('T', n))); is('and not in the page', times(() => doc.createElement(n)), thrice(bare(n))); is('copied there', say(root.firstChild.cloneNode()), of('T', n));
        \\  customElements.define(n, class U extends HTMLElement { made = 'U'; });
        \\  is('in both', [times(inS), times(() => doc.createElement(n))].join(' '), [thrice(of('T', n)), thrice(of('U', n))].join(' '));
        \\  return answer();
        \\})()
    );
    // A document's registry is another one from here on.
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), d = doc.implementation.createHTMLDocument(''), S = new CustomElementRegistry(), made = () => [0, 1, 2].map(() => d.createElement(n).customElementRegistry);
        \\  customElements.define(n, class V extends HTMLElement { made = 'V'; });
        \\  is('a document with none', times(() => d.createElement(n)), thrice(bare(n))); is('its elements have none', made().every((r) => r === null), true);
        \\  is('a copy for the page', say(doc.importNode(d.createElement(n))), of('V', n));
        \\  S.initialize(d); is('it has one', d.customElementRegistry === S, true); is('and its elements', made().every((r) => r === S), true);
        \\  return answer();
        \\})()
    );
    try fixture.expectOk(
        \\(() => {
        \\  const n = fresh(), other = fresh(), withIs = () => doc.createElement(n, { is: other });
        \\  is('without', times(() => doc.createElement(n)), thrice(bare(n)));
        \\  is('with an is value', [withIs(), withIs()].map((e) => e.outerHTML).join(), `<${n} is="${other}"></${n}>,<${n} is="${other}"></${n}>`);
        \\  is('its copy', [withIs().cloneNode(), withIs().cloneNode(true), doc.importNode(withIs())].map((e) => e.outerHTML).join(), Array(3).fill(`<${n} is="${other}"></${n}>`).join());
        \\  is('the next one without', doc.createElement(n).outerHTML + doc.createElement(n).cloneNode().outerHTML, `<${n}></${n}><${n}></${n}>`);
        \\  const button = () => doc.createElement('button', { is: other }), b = [button(), button()], c = b[0].cloneNode();
        \\  is('a built-in one that waits', [...b, c].map((e) => e.outerHTML + e.matches(':defined')).join(), Array(3).fill(`<button is="${other}"></button>false`).join());
        \\  customElements.define(other, class W extends HTMLButtonElement { made = 'W'; }, { extends: 'button' });
        \\  is('defined', [button(), b[0].cloneNode()].map((e) => e.made + e.matches(':defined')).join(), 'Wtrue,Wtrue'); is('from before', b[1].made, undefined); customElements.upgrade(b[1]); is('upgraded', b[1].made, 'W');
        \\  return answer();
        \\})()
    );
}

fn namesOf(fixture: *Fixture) usize {
    const table = fixture.browser.scope.existingTable(.element_names, dom.element_name.Table) orelse return 0;
    return table.count();
}

test "a page that makes a new name each time keeps the records of some, and what it dropped is another's next" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.collect();
    const live = dom.instance_bridge.entryCount(fixture.browser.scope);
    const names = namesOf(&fixture);
    try fixture.expectOk(
        \\(() => { let k = 0; for (let i = 0; i < 2000; i++) { const n = 'z-' + i, a = doc.createElement(n), b = doc.createElement(n); if (a !== b && a.localName === n && b.localName === n && b.cloneNode().localName === n) k++; } return k === 2000 ? 'ok' : 'k=' + k; })()
    );
    try fixture.collect();
    try fixture.expectOk("'ok'");
    errdefer std.debug.print("{d} names for {d}, {d} nodes for {d}\n", .{ namesOf(&fixture), names, dom.instance_bridge.entryCount(fixture.browser.scope), live });
    // A name whose last element is a word of an old frame stays with it.
    try testing.expect(dom.instance_bridge.entryCount(fixture.browser.scope) <= live + 5);
    try testing.expect(namesOf(&fixture) <= names + 300);
    // The names of a turn that is over go with what the document prepared (the system is short of memory: dom.prepared_elements.forgetAll).
    dom.prepared_elements.forgetAll(fixture.browser.scope);
    try testing.expect(namesOf(&fixture) <= names + 5);
}
