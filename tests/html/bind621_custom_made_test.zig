//! Lane bind621 (GitHub #951): `document.createElement('x-thing')`, for a custom element that the page defined, makes the element as the
//! document's last one of the definition was, and runs the class by one entry into the engine.
//!
//! A page of components makes thousands: each looked its definition up three times, kept the constructor, the registry and the element by a
//! strong handle each - the element's until the next microtask - and ended by its steps.
//!
//! - the second element of a definition and the later ones take no handle of the engine's, no block for the definition, and leave their storage to
//!   the next ones;
//! - what they are, and what happens when a class throws, returns another object, or does to its element what DOM forbids, is what Chrome 160 says:
//!   the two scripts below gave "ok" there, but for the one row that says so;
//! - an element is the object its class made, with all that the class and the page gave it, whatever the collector does between, for as long as script
//!   or a tree has it; and so it is in a frame, until its realm ends, and when it ends while the class runs.
const std = @import("std");
const testing = std.testing;
const h = @import("refcount_holders_helpers.zig");
const runtime = h.runtime;
const dom = h.dom;
const engine = h.engine;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "a page's custom elements take no handle of the engine's each" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // What the page keeps once is made with the first ones.
    try fixture.expectOk("customElements.define('x-one', class extends HTMLElement { constructor() { super(); this.a = 1; } }); document.createElement('x-one'); document.createElement('x-one').a === 1 ? 'ok' : 'no'");
    for ([_][]const u8{
        loopOf("if (document.createElement('x-one').a === 1) k++;"),
        // By a script's own `new` too (GitHub #963, node650_new_element_test.zig); `get` answers with a handle.
        loopOf("if (new (customElements.get('x-one'))().a === 1) k++;"),
    }, [_]i64{ 100, 200 }) |loop, most| {
        const before = try fixture.counter("globals_created");
        try fixture.expectOk(loop);
        const made = try fixture.counter("globals_created") - before;
        errdefer std.debug.print("{d} handles of {s}\n", .{ made, loop });
        try testing.expect(made < most);
    }
}

test "a realm whose page asked for no other node yet makes its custom elements so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow; 'ok'");
    const before = try fixture.counter("known_element_constructions");
    try fixture.expectOk("frame.eval(\"customElements.define('x-in', class extends HTMLElement { a = 1; }); let k = 0; for (let i = 0; i < 100; i++) if (document.createElement('x-in').a === 1) k++; k === 100 ? 'ok' : 'no'\")");
    const known = try fixture.counter("known_element_constructions") - before;
    errdefer std.debug.print("{d} of 100 were made in one entry into the engine\n", .{known});
    // The first is made the general way: there is none before it to be made like.
    try testing.expect(known >= 98);
}

test "what a class makes, throws, returns and does to its element is what the standard says, from the first element on" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const html = 'http://www.w3.org/1999/xhtml';
        \\  const makers = {
        \\    direct: (d, n) => d.createElement(n), generic: (d, n) => d.createElement(n, undefined), ns: (d, n) => d.createElementNS(html, n),
        \\  };
        \\  let errors = [], count = 0;
        \\  const seen = (e) => { errors.push(e.error ? e.error.name : e.message); e.preventDefault(); };
        \\  addEventListener('error', seen);
        \\  const taken = () => { const all = errors.join(); errors = []; return all; };
        \\  const wrong = [];
        \\  // What an element is, in words.
        \\  const say = (e, C, n) => e === null ? 'null' : [
        \\    e.constructor === C ? 'C' : e.constructor.name, e.localName === n ? 'n' : e.localName, e.namespaceURI === html ? 'html' : e.namespaceURI, e.prefix,
        \\    e.ownerDocument === document ? 'document' : 'another', e.attributes.length, e.childNodes.length, e.parentNode === null ? 'alone' : 'with a parent',
        \\    e.matches(':defined') ? 'defined' : 'undefined', Object.getPrototypeOf(e) === C.prototype ? 'its prototype' : 'another prototype',
        \\  ].join();
        \\  const plain = 'C,n,html,,document,0,0,alone,defined,its prototype', failed = 'HTMLUnknownElement,n,html,,document,0,0,alone,undefined,another prototype';
        \\  // Each: the class of a name, and what a made element is; run for a first element and for later ones, by each maker.
        \\  const cases = {
        \\    'nothing of its own': [() => class extends HTMLElement {}, plain, ''],
        \\    'fields': [() => class extends HTMLElement { f = 1; #p = 2; constructor() { super(); this.mark = 3; } get sum() { return this.f + this.#p + this.mark; } }, plain, '', (e) => e.sum === 6 && Object.keys(e).join() === 'f,mark'],
        \\    'throws': [() => class extends HTMLElement { constructor() { super(); throw new RangeError('x'); } }, failed, 'RangeError'],
        \\    'throws before super': [() => class extends HTMLElement { constructor() { throw new RangeError('x'); } }, failed, 'RangeError'],
        \\    'throws no error': [() => class extends HTMLElement { constructor() { super(); throw { name: 'mine' }; } }, failed, 'mine'],
        \\    'no super': [() => class extends HTMLElement { constructor() { } }, failed, 'ReferenceError'],
        \\    'super twice': [() => class extends HTMLElement { constructor() { super(); super(); } }, failed, 'ReferenceError'],
        \\    'returns an object': [() => class extends HTMLElement { constructor() { super(); return {}; } }, failed, 'TypeError'],
        \\    'returns a function': [() => class extends HTMLElement { constructor() { super(); return () => {}; } }, failed, 'TypeError'],
        \\    'returns a text node': [() => class extends HTMLElement { constructor() { super(); return new Text(); } }, failed, 'TypeError'],
        \\    'returns null': [() => class extends HTMLElement { constructor() { super(); return null; } }, failed, 'TypeError'],
        \\    'returns undefined': [() => class extends HTMLElement { constructor() { super(); return undefined; } }, plain, ''],
        \\    'returns a div': [() => class extends HTMLElement { constructor() { super(); return document.createElement('div'); } }, failed, 'NotSupportedError'],
        \\    'returns another of its class': [() => { let inner = false; const C = class extends HTMLElement { constructor() { super(); this.inner = inner; if (inner) return; inner = true; try { return new C(); } finally { inner = false; } } }; return C; }, plain, '', (e) => e.inner],
        \\    'makes another of its class': [() => { let inner = false; const C = class extends HTMLElement { constructor() { super(); this.inner = inner; if (inner) return; inner = true; this.other = new C(); inner = false; } }; return C; }, plain, '', (e) => !e.inner && e.other.inner && e.other !== e],
        \\    'an attribute': [() => class extends HTMLElement { constructor() { super(); this.setAttribute('a', 'b'); } }, failed, 'NotSupportedError'],
        \\    'an attribute that goes': [() => class extends HTMLElement { constructor() { super(); this.setAttribute('a', 'b'); this.removeAttribute('a'); } }, plain, ''],
        \\    'a child': [() => class extends HTMLElement { constructor() { super(); this.append('x'); } }, failed, 'NotSupportedError'],
        \\    'a child that goes': [() => class extends HTMLElement { constructor() { super(); this.append('x'); this.firstChild.remove(); } }, plain, ''],
        \\    'a parent': [() => class extends HTMLElement { constructor() { super(); document.createElement('div').append(this); } }, failed, 'NotSupportedError'],
        \\    'a parent that goes': [() => class extends HTMLElement { constructor() { super(); document.createElement('div').append(this); this.remove(); } }, plain, ''],
        \\    'another document': [() => class extends HTMLElement { constructor() { super(); document.implementation.createHTMLDocument('').adoptNode(this); } }, failed, 'NotSupportedError'],
        \\    'a shadow root, listeners and internals': [() => class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<slot></slot>'; this.addEventListener('ping', () => this.pinged = true); this.own = this.attachInternals(); } }, plain, '',
        \\      (e) => { e.dispatchEvent(new Event('ping')); return e.pinged && e.shadowRoot.host === e && e.shadowRoot.innerHTML === '<slot></slot>' && e.own.shadowRoot === e.shadowRoot; }],
        \\    'form-associated': [() => class extends HTMLElement { static formAssociated = true; constructor() { super(); this.own = this.attachInternals(); } }, plain, '',
        \\      (e) => { const form = document.createElement('form'); form.append(e); const f = e.own.form; e.remove(); return f === form && e.own.form === null; }],
        \\    'a class of a class': [() => class extends (class extends HTMLElement { constructor() { super(); this.a = 1; } hi() { return this.a + this.b; } }) { constructor() { super(); this.b = 2; } }, plain, '', (e) => e.hi() === 3],
        \\    'an old constructor': [() => { function F() { return Reflect.construct(HTMLElement, [], F); } F.prototype = Object.create(HTMLElement.prototype, { constructor: { value: F }, hi: { value() { return 'hi'; } } }); Object.setPrototypeOf(F, HTMLElement); return F; }, plain, '', (e) => e.hi() === 'hi'],
        \\    'asks for its document': [() => class extends HTMLElement { constructor() { super(); this.was = [this.ownerDocument === document, this.localName.startsWith('x-'), this.isConnected, this.matches(':defined'), this.outerHTML === `<${this.localName}></${this.localName}>`].join(); } }, plain, '', (e) => e.was === 'true,true,false,true,true'],
        \\  };
        \\  for (const [name, [define, wanted, reported, more]] of Object.entries(cases)) for (const [how, make] of Object.entries(makers)) {
        \\    const n = 'x-made-' + count++, C = define();
        \\    customElements.define(n, C);
        \\    const all = [];
        \\    for (let i = 0; i < 4; i++) {
        \\      const e = make(document, i === 3 && how !== 'ns' ? n.toUpperCase() : n), got = say(e, C, n), said = taken();
        \\      if (got !== wanted) wrong.push(`${name}, ${how} ${i}: [${got}]`);
        \\      if (said !== reported) wrong.push(`${name}, ${how} ${i} reported [${said}], not [${reported}]`);
        \\      if (more && !more(e)) wrong.push(`${name}, ${how} ${i}: not whole`);
        \\      if (all.includes(e)) wrong.push(`${name}, ${how} ${i}: the same object`);
        \\      all.push(e);
        \\      if (taken()) wrong.push(`${name}, ${how} ${i}: reported after`);
        \\    }
        \\  }
        \\  removeEventListener('error', seen);
        \\  return wrong.length ? wrong.length + ': ' + wrong.join('; ') : 'ok';
        \\})()
    );
}

test "a definition, its registry, its document and its class's prototype are asked for again for every element" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (Chrome 160 has no active custom element constructor map, and throws a TypeError in "a class of another realm"; and it
    // leaves the is value in "an is value that goes", which DOM create an element step 5.1.4.10 sets to null.)
    try fixture.expectOk(
        \\(() => {
        \\  const html = 'http://www.w3.org/1999/xhtml';
        \\  const wrong = [], is = (name, got, wanted) => { if (got !== wanted) wrong.push(`${name}: [${got}], not [${wanted}]`); };
        \\  const errors = [], seen = (e) => { errors.push(e.error ? e.error.name : e.message); e.preventDefault(); };
        \\  addEventListener('error', seen);
        \\  const taken = () => errors.splice(0).join();
        \\  let count = 0;
        \\  const name = () => 'x-reg-' + count++;
        \\  const twice = (f) => [f(), f(), f()].at(-1);
        \\
        \\  // An element made before its name is defined, and after.
        \\  {
        \\    const n = name(), early = twice(() => document.createElement(n));
        \\    is('before', early.constructor.name + early.matches(':defined'), 'HTMLElementfalse');
        \\    class C extends HTMLElement {}
        \\    customElements.define(n, C);
        \\    is('after', twice(() => document.createElement(n)).constructor === C, true);
        \\    is('the early one', early.constructor.name, 'HTMLElement');
        \\    document.body.append(early);
        \\    is('the early one, inserted', early.constructor === C && early.matches(':defined'), true);
        \\    early.remove();
        \\    is('another name', twice(() => document.createElement(n + 'x')).constructor.name, 'HTMLElement');
        \\  }
        \\  // new C(), Reflect.construct, and the interface's own constructor.
        \\  {
        \\    const n = name();
        \\    class C extends HTMLElement { constructor() { super(); this.a = 1; } }
        \\    const illegal = (f) => { try { f(); return 'none'; } catch (e) { return e.constructor === TypeError ? 'TypeError' : e.name; } };
        \\    is('new, not defined', illegal(() => new C()), 'TypeError');
        \\    customElements.define(n, C);
        \\    const e = twice(() => new C());
        \\    is('new', [e.localName === n, e.a, e.ownerDocument === document, e.matches(':defined'), e.outerHTML === `<${n}></${n}>`].join(), 'true,1,true,true,true');
        \\    is('Reflect.construct', twice(() => Reflect.construct(HTMLElement, [], C)).constructor === C, true);
        \\    is('new HTMLElement', illegal(() => new HTMLElement()), 'TypeError');
        \\    is('HTMLElement()', illegal(() => HTMLElement()), 'TypeError');
        \\    is('a class of a class that is not defined', illegal(() => new (class extends C {})()), 'TypeError');
        \\    is('HTMLDivElement for it', illegal(() => Reflect.construct(HTMLDivElement, [], C)), 'TypeError');
        \\    const own = Object.create(null), D = new Proxy(C, { get(t, k, r) { return k === 'prototype' ? own : Reflect.get(t, k, r); } });
        \\    is('a proxy', illegal(() => new D()), 'TypeError');
        \\  }
        \\  // A prototype that a script replaces.
        \\  {
        \\    const n = name();
        \\    function F() { return Reflect.construct(HTMLElement, [], F); }
        \\    F.prototype = Object.create(HTMLElement.prototype, { which: { value: 1 } });
        \\    customElements.define(n, F);
        \\    is('its first prototype', twice(() => document.createElement(n)).which, 1);
        \\    F.prototype = Object.create(HTMLElement.prototype, { which: { value: 2 } });
        \\    is('its second', twice(() => document.createElement(n)).which, 2);
        \\    F.prototype = 5;
        \\    const e = twice(() => document.createElement(n));
        \\    is('none', e.which + ',' + (e.localName === n), 'undefined,true');
        \\  }
        \\  // Upgrades: of an element script has, of one it has not, of one that fails, and of one whose class makes another.
        \\  {
        \\    const n = name(), order = [];
        \\    document.body.insertAdjacentHTML('beforeend', `<div id=up><${n} a=1><b></b></${n}><${n}></${n}></div>`);
        \\    const div = document.getElementById('up'), first = div.firstChild;
        \\    first.mark = 1;
        \\    class C extends HTMLElement {
        \\      static observedAttributes = ['a'];
        \\      constructor() { super(); order.push([this.localName === n, this.childNodes.length, this.getAttribute('a'), this.parentNode === div, this.mark, this.matches(':defined')].join()); this.done = true; }
        \\      connectedCallback() { order.push('connected'); }
        \\      attributeChangedCallback(...given) { order.push(given.join()); }
        \\      disconnectedCallback() { order.push('gone'); }
        \\    }
        \\    customElements.define(n, C);
        \\    is('upgrades', order.splice(0).join(' '), 'true,1,1,true,1,false a,,1, connected true,0,,true,,false connected');
        \\    is('the same object', [first === div.firstChild, first.mark, first.done, first.constructor === C, div.lastChild.done, div.lastChild.constructor === C, Object.getPrototypeOf(div.lastChild) === C.prototype].join(), '1,true,true,true,true,true'.replace(/^/, 'true,'));
        \\    const made = twice(() => document.createElement(n));
        \\    order.length = 0;
        \\    made.setAttribute('a', 2); div.append(made); made.remove();
        \\    is('reactions', order.join(' '), 'a,,2, connected gone');
        \\    order.length = 0;
        \\    div.innerHTML = `<${n}></${n}>`;
        \\    is('by innerHTML', order.splice(0).join(' '), 'true,0,,true,,false connected gone gone');
        \\    const loose = document.createElement('div');
        \\    loose.innerHTML = `<${n}></${n}>`;
        \\    is('not yet', loose.firstChild.constructor === C, true);
        \\    div.remove();
        \\  }
        \\  {
        \\    const n = name(), body = document.body;
        \\    body.insertAdjacentHTML('beforeend', `<${n}></${n}><${n}></${n}>`);
        \\    let which = 0;
        \\    class C extends HTMLElement { constructor() { if (which++ === 0) { super(); throw new RangeError('x'); } super(); return document.createElement('div'); } }
        \\    const both = [...document.querySelectorAll(n)];
        \\    customElements.define(n, C);
        \\    is('failed upgrades', taken(), 'RangeError,TypeError');
        \\    is('are not defined', both.map((e) => e.matches(':defined') + ',' + (e.constructor === C)).join(' '), 'false,true false,true');
        \\    both.forEach((e) => e.remove());
        \\  }
        \\  {
        \\    // HTML 3.2.3 step 12: the element on the class's construction stack is what the class's next super() gives, whoever asked.
        \\    const n = name(), seen = [];
        \\    document.body.insertAdjacentHTML('beforeend', `<${n}></${n}>`);
        \\    const e = document.body.lastChild;
        \\    let first = true;
        \\    class C extends HTMLElement { constructor() { let other; if (first) { first = false; other = document.createElement(n); } super(); seen.push(this === e); } }
        \\    customElements.define(n, C);
        \\    is('a class that makes its own before super', [seen.join(), taken()].join(' '), 'true NotSupportedError,TypeError');
        \\    e.remove();
        \\    is('and after it', [twice(() => document.createElement(n)).constructor === C, taken()].join(), 'true,');
        \\  }
        \\  {
        \\    // DOM create an element step 5.1.4.10: what a class gives has no is value, even an element that is upgraded and had one.
        \\    const n = name(), e = document.createElement(n, { is: 'x-other' });
        \\    let first = true, inner;
        \\    class C extends HTMLElement { constructor() { if (first) { first = false; inner = document.createElement(n); } super(); } }
        \\    is('an is value', e.outerHTML, `<${n} is="x-other"></${n}>`);
        \\    customElements.define(n, C);
        \\    customElements.upgrade(e);
        \\    is('an is value that goes', [inner === e, e.outerHTML, taken()].join(), `true,<${n}></${n}>,TypeError`);
        \\  }
        \\  // Another registry for the same name, and the same class in two.
        \\  if (globalThis.CustomElementRegistry && CustomElementRegistry.prototype.initialize) {
        \\    const n = name(), scoped = new CustomElementRegistry();
        \\    class C extends HTMLElement {} class S extends HTMLElement {} class B extends HTMLElement {}
        \\    customElements.define(n, C); scoped.define(n, S);
        \\    const other = name(); customElements.define(other, B); scoped.define(other, B);
        \\    for (let i = 0; i < 3; i++) {
        \\      const g = document.createElement(n), s = document.createElement(n, { customElementRegistry: scoped });
        \\      is('two registries ' + i, [g.constructor === C, s.constructor === S, g.customElementRegistry === customElements, s.customElementRegistry === scoped].join(), 'true,true,true,true');
        \\      const gb = document.createElement(other), sb = document.createElement(other, { customElementRegistry: scoped });
        \\      is('a class in two ' + i, [gb.constructor === B, sb.constructor === B, gb.customElementRegistry === customElements, sb.customElementRegistry === scoped].join(), 'true,true,true,true');
        \\    }
        \\  }
        \\  // Documents that have no registry, and a frame's.
        \\  {
        \\    const n = name();
        \\    class C extends HTMLElement {}
        \\    customElements.define(n, C);
        \\    twice(() => document.createElement(n));
        \\    const plain = document.implementation.createHTMLDocument('');
        \\    is('a document of its own', twice(() => plain.createElement(n)).constructor.name, 'HTMLElement');
        \\    const xml = document.implementation.createDocument(null, null);
        \\    is('an XML document', [xml.createElement(n).constructor.name, xml.createElement(n).namespaceURI, xml.createElementNS(html, n).constructor.name].join(), 'Element,,HTMLElement');
        \\    const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow, d = w.document;
        \\    is('a frame', twice(() => d.createElement(n)).constructor === w.HTMLElement, true);
        \\    const F = w.eval('(class F extends HTMLElement { constructor() { super(); this.f = 1; } })');
        \\    w.customElements.define(n, F);
        \\    const f = twice(() => d.createElement(n));
        \\    is('its own class', [f.constructor === F, f.f, f.ownerDocument === d, f instanceof w.HTMLElement, f instanceof HTMLElement].join(), 'true,1,true,true,false');
        \\    is('the page keeps its', twice(() => document.createElement(n)).constructor === C, true);
        \\    // The page's class in the frame's registry: the constructor steps make it in the page's document.
        \\    const away = name();
        \\    class P extends HTMLElement {}
        \\    w.customElements.define(away, P);
        \\    w.addEventListener('error', seen);
        \\    const made = twice(() => d.createElement(away));
        \\    is('a class of another realm', [made.constructor === w.HTMLUnknownElement, taken()].join(), 'true,NotSupportedError,NotSupportedError,NotSupportedError');
        \\    frame.remove();
        \\    is('with the frame gone', [f.constructor === F, f.f].join(), 'true,1');
        \\  }
        \\  // Copies.
        \\  {
        \\    const n = name();
        \\    class C extends HTMLElement { constructor() { super(); this.a = 1; } }
        \\    customElements.define(n, C);
        \\    const e = twice(() => document.createElement(n)), copy = e.cloneNode();
        \\    is('a copy', [copy.constructor === C, copy.a, copy !== e, copy.localName === n].join(), 'true,1,true,true');
        \\    const t = document.createElement('template');
        \\    t.innerHTML = `<${n}></${n}>`;
        \\    is('of a template', [t.content.firstChild.constructor.name, document.importNode(t.content, true).firstChild.constructor === C].join(), 'HTMLElement,true');
        \\  }
        \\  removeEventListener('error', seen);
        \\  return wrong.length ? wrong.length + ': ' + wrong.join('; ') : 'ok';
        \\})()
    );
}

const program =
    \\// A page of components, whatever the collector does between: an element that script made, or that was upgraded, is the object its class made, with
    \\// all that the class and the page gave it, for as long as script or a tree has it.
    \\// More than V8's young generation has room for.
    \\globalThis.young = () => { for (let i = 0; i < 2200; i++) new Array(1000).fill(i); };
    \\globalThis.components = (document, HTMLElement, customElements, prefix) => {
    \\  const classes = [
    \\    class extends HTMLElement {},
    \\    class extends HTMLElement { constructor() { super(); this.made = this.localName; } },
    \\    class extends HTMLElement { constructor() { young(); super(); this.made = this.localName; young(); } },
    \\    class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<p><slot></slot></p>'; this.heard = 0; this.addEventListener('x', () => this.heard++); } },
    \\    class extends HTMLElement { #own = {}; constructor() { super(); this.own = this.#own; if (!inside && classes.next) { inside = true; this.child = document.createElement(classes.next); inside = false; } } same() { return this.own === this.#own; } },
    \\    class extends HTMLElement { constructor() { super(); if (Math.imul(++fails, 7) % 3 === 0) throw 0; } },
    \\  ];
    \\  let inside = false, fails = 0;
    \\  const names = classes.map((C, i) => { const n = `${prefix}-${i}`; customElements.define(n, C); return n; });
    \\  classes.next = names[1];
    \\  return { classes, names };
    \\};
    \\globalThis.program = (seed, turns, document, parts) => {
    \\  let state = seed >>> 0;
    \\  const next = (n) => { state = Math.imul(state ^ (state >>> 15), 0x2c1b3c6d) + 0x297a2d39 >>> 0; return (state >>> 8) % n; };
    \\  const { classes, names } = parts, kept = [], body = document.body, html = 'http://www.w3.org/1999/xhtml';
    \\  const know = (e, i, how) => { const mark = {}; e.mark = mark; kept.push({ e, i, mark, how, failed: e.constructor.name === 'HTMLUnknownElement' }); };
    \\  const check = ({ e, i, mark, how, failed }) => {
    \\    const say = (what) => { throw new Error(`${names[i]} ${how}: ${what}`); };
    \\    if (e.mark !== mark) say('lost what the page gave it');
    \\    if (e.localName !== names[i] || e.namespaceURI !== html) say('is ' + e.localName);
    \\    if (failed) return;
    \\    if (e.constructor !== classes[i] || !(e instanceof classes[i]) || !e.matches(':defined')) say('lost its class');
    \\    if ((i === 1 || i === 2) && e.made !== names[i]) say('lost its field');
    \\    if (i === 3) { const heard = e.heard; e.dispatchEvent(new Event('x')); if (e.heard !== heard + 1 || e.shadowRoot.host !== e) say('lost its listener or its root'); }
    \\    if (i === 4 && (!e.same() || e.child && (e.child.localName !== names[1] || e.child.made !== names[1]))) say('lost what it holds');
    \\  };
    \\  const quiet = (e) => e.preventDefault();
    \\  document.defaultView.addEventListener('error', quiet);
    \\  for (let turn = 0; turn < turns; turn++) {
    \\    const i = next(names.length), n = names[i];
    \\    switch (next(12)) {
    \\      case 0: case 1: case 2: know(document.createElement(n), i, 'createElement'); break;
    \\      case 3: know(document.createElementNS(html, n), i, 'createElementNS'); break;
    \\      case 4: try { know(new classes[i](), i, 'new'); } catch { } break;
    \\      case 5: { const div = document.createElement('div'); div.innerHTML = `<${n}></${n}>`; const e = next(2) ? div.firstChild : null; body.append(div); if (div.firstChild.constructor === classes[i] && div.firstChild.matches(':defined')) know(e ?? div.firstChild, i, 'innerHTML'); if (next(2)) div.remove(); break; }
    \\      case 6: if (kept.length) { const one = kept[next(kept.length)]; if (!one.failed) { const copy = one.e.cloneNode(); if (copy.constructor === classes[one.i] && copy.matches(':defined')) know(copy, one.i, 'a copy'); } } break;
    \\      case 7: if (kept.length) body.append(kept[next(kept.length)].e); break;
    \\      case 8: if (kept.length) kept[next(kept.length)].e.remove(); break;
    \\      case 9: kept.splice(next(kept.length + 1), 1 + next(4)); break;
    \\      case 10: for (let k = 0; k < 20; k++) document.createElement(n); break;
    \\      case 11: if (next(4)) young(); else TestUtils.gc(); break;
    \\    }
    \\    if (kept.length) check(kept[next(kept.length)]);
    \\    if (kept.length > 60) kept.splice(0, 30);
    \\  }
    \\  kept.forEach(check);
    \\  for (const e of [...body.children]) e.remove();
    \\  document.defaultView.removeEventListener('error', quiet);
    \\  return kept.length;
    \\};
;

fn elementsStayTheirClasses() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(program);
    try page.run("globalThis.parts = components(document, HTMLElement, customElements, 'x-page');");
    for ([_]u32{ 1, 951, 7741, 0xbead }) |seed| {
        var source: [96]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source, "program({d}, 400, document, parts);", .{seed}));
        try page.run("TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "an element stays the object its class made, whatever the page and the collector do" {
    try h.onFreshThread(elementsStayTheirClasses);
}

fn framesEndWithTheirs() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(program);
    // Each frame has classes of its own; what script keeps of them outlives it, and what the next frame makes is its own.
    try page.run("globalThis.held = [];");
    for (0..4) |i| {
        var source: [2048]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source,
            \\{{ const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
            \\  w.young = young;
            \\  const parts = w.eval('(' + components + ')')(w.document, w.HTMLElement, w.customElements, 'x-frame');
            \\  program({d}, 150, w.document, parts);
            \\  const e = w.document.createElement('x-frame-1'), C = parts.classes[1]; e.mark = {d};
            \\  held.push(() => e.mark === {d} && e instanceof C && e.made === 'x-frame-1'); frame.remove(); }}
        , .{ i + 11, i, i }));
        try page.run("TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
        try page.run("if (!held.every((f) => f())) throw new Error('a frame that went took its elements'); if (held.length > 2) held.shift();");
    }
}

test "a frame's elements are its own, and those that script keeps outlive it" {
    try h.onFreshThread(framesEndWithTheirs);
}

fn aRealmEndsUnderItsClass() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(program);
    // The class takes its own frame away, before super(), after it, or in the class of a child that it makes; the third element is made as the second was.
    for ([_][]const u8{
        "frame.remove(); page.young(); super();",                                                                                                             "super(); frame.remove(); page.young();",
        "super(); this.attachShadow({ mode: 'open' }).innerHTML = '<x-gone></x-gone>'; if (this.shadowRoot.firstChild) frame.remove(); page.TestUtils.gc();",
    }) |body| {
        var source: [2048]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source,
            \\{{ const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow, d = w.document;
            \\  w.frame = frame; w.page = window; w.addEventListener('error', (e) => e.preventDefault()); w.turns = 0;
            \\  w.customElements.define('x-gone', w.eval(`(class extends HTMLElement {{ constructor() {{ if (turns++ < 2) super(); else {{ {s} }} }} }})`));
            \\  d.createElement('x-gone'); d.createElement('x-gone');
            \\  let e = null; try {{ e = d.createElement('x-gone'); }} catch {{ }}
            \\  if (e && e.localName !== 'x-gone') throw new Error('another element');
            \\  TestUtils.gc(); if (e && e.localName !== 'x-gone') throw new Error('another element after a collection'); }}
        , .{body}));
        try page.run("TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
        try page.run("TestUtils.gc();");
    }
}

test "a class that takes its own frame away leaves an element or an exception, and nothing that is gone" {
    try h.onFreshThread(aRealmEndsUnderItsClass);
}

const round_size = 3000;

/// Turns of `page`'s loop as on a machine that was busy for an hour since that loop had nothing left to do. What `page.run` runs is no work of the
/// loop's, and one that is idle for 200 ms gives the storage back (GitHub #1635). Several, for one that finds something to do is not idle.
fn turnsAnHourLater(page: h.Page) !void {
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    for (0..3) |_| {
        loop.memory_idle = .{ .idle_since_ns = 0 };
        _ = try page.browser.runEventLoopBlocking(20);
    }
}

fn droppedOnesAreTheNextOnes() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    const queue = engine.deferredTeardownOf(page.browser.getAgent() orelse return error.NoAgent) orelse return error.NoQueue;
    try page.run("customElements.define('x-drop', class extends HTMLElement { constructor() { super(); this.a = 1; } });");
    try page.run("globalThis.round = (young) => { for (let i = 0; i < 3000; i++) { const e = document.createElement('x-drop'); if (e.a !== 1 || e.hasAttributes() || e.firstChild || e.parentNode || !e.matches('x-drop:defined')) throw new Error('not new'); if (i % 3 === 0) e.id = 'a' + i; if (young && i % 1000 === 999) for (let j = 0; j < 1000; j++) globalThis.junk = new Array(2000).fill(j); } };");
    // The engine's own young collections come in the middle of a round, or not at all: what they find dead goes sooner, and that is all.
    for ([_][]const u8{ "round(false);", "round(true);" }) |round| {
        errdefer std.debug.print("{s}\n", .{round});
        for (0..2) |_| {
            try page.run(round);
            try page.run("TestUtils.gc();");
            try turnsAnHourLater(page);
        }
        for (0..3) |_| {
            const before = scope.slab.stats().total_allocated;
            const gone = queue.books.freed_lone;
            try page.run(round);
            const asked = scope.slab.stats().total_allocated - before;
            try page.run("TestUtils.gc();");
            errdefer std.debug.print("{d} elements asked of the heap, {d} went at once\n", .{ asked, queue.books.freed_lone - gone });
            try testing.expect(asked < round_size * 2 / 3);
            try testing.expect(queue.books.freed_lone - gone >= round_size - 64);
        }
    }
}

test "the elements that a page dropped leave their storage to the next ones, which are new whatever those were" {
    try h.onFreshThread(droppedOnesAreTheNextOnes);
}
