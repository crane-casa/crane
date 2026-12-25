//! Lane node650 (GitHub #963): `new Thing()`, for a custom element's class that the page wrote, makes the element as the document's last one
//! of the definition was, as `document.createElement('x-thing')` does (GitHub #951, bind621_custom_made_test.zig).
//!
//! A page of components makes them either way. The call of super() that a script's own `new` leads to looked for all that HTML 3.2.3 "HTML
//! element constructors" asks: the interface object, the registry, the definition, the document. It made fourteen strong handles for that,
//! and they were gone again when it returned.
//!
//! - From the second element of a definition on nothing is looked for: the class is known by its identity, and so are its document and all
//!   that the element is made from. No handle is made.
//! - Where another construction of the same class is under way, that one says which element the constructor gives, or in which registry the
//!   definition is looked up (steps 3 and 12-15): there the steps themselves are run, and so they are for a class whose `prototype` a script
//!   may replace, for another interface's constructor and for a class that is nobody's.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// `loop`, which constructs 100 elements in the page, or in what it is told to run in.
fn expectKnown(fixture: *Fixture, loop: []const u8) !void {
    const known_before = try fixture.counter("known_element_constructions");
    const handles_before = try fixture.counter("globals_created");
    try fixture.expectOk(loop);
    const handles = try fixture.counter("globals_created") - handles_before;
    const known = try fixture.counter("known_element_constructions") - known_before;
    errdefer std.debug.print("{d} of 100 were known, and {d} handles made: {s}\n", .{ known, handles, loop });
    // The first of a class is made by the steps: there is none before it to be made like. What the page keeps once is made then.
    try testing.expect(known >= 98);
    try testing.expect(handles < 100);
}

test "an element that a script makes with new is made as its document's last one was" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\class A extends HTMLElement { constructor() { super(); this.a = 1; } }
        \\class B extends A { b = 2; }
        \\class C extends HTMLElement {}
        \\class Holder extends HTMLElement { constructor() { super(); this.child = new C(); } }
        \\customElements.define('x-a', A); customElements.define('x-b', B); customElements.define('x-c', C); customElements.define('x-holder', Holder);
        \\new Holder().child.localName === 'x-c' && new Holder().child instanceof C ? 'ok' : 'no'
    );
    for ([_][]const u8{
        loopOf("const e = new A(); if (e.a === 1 && e.localName === 'x-a') k++;"),
        loopOf("const e = new B(); if (e.a + e.b === 3 && e.localName === 'x-b') k++;"),
        loopOf("const e = new C(); if (e instanceof C && e.localName === 'x-c') k++;"),
        // Two in turn, and one in the class of another, which `new` makes or `createElement`.
        loopOf("const e = i % 2 ? new A() : new C(); if (e.localName === (i % 2 ? 'x-a' : 'x-c')) k++;"),
        loopOf("if (new Holder().child instanceof C) k++;"),
        loopOf("if (document.createElement('x-holder').child instanceof C) k++;"),
        // The class's own steps are not run: its prototype and its name are all that the element has of it.
        loopOf("const e = Reflect.construct(HTMLElement, [], A); if (e instanceof A && e.a === undefined && e.localName === 'x-a') k++;"),
    }) |loop| try expectKnown(&fixture, loop);
}

test "an element that a frame's script makes with new is the frame's, and made so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow; 'ok'");
    // The frame's document made no other node.
    try expectKnown(&fixture, "frame.eval(\"class In extends HTMLElement { a = 1; } customElements.define('x-in', In); globalThis.In = In; let k = 0; for (let i = 0; i < 100; i++) if (new In().a === 1) k++; k === 100 ? 'ok' : 'no'\")");
    // Its class's elements are its document's, whoever asks for them; and the page's class of the same name makes the page's.
    try expectKnown(&fixture, loopOf("const e = new frame.In(); if (e.ownerDocument === frame.document && e instanceof frame.HTMLElement) k++;"));
    try fixture.expectOk("globalThis.Out = class extends HTMLElement {}; customElements.define('x-in', Out); 'ok'");
    try expectKnown(&fixture, loopOf("const e = new Out(), f = new frame.In(); if (e.ownerDocument === document && f.ownerDocument === frame.document) k++;"));
}

test "a construction that is under way says which element new gives, and in which registry its class is looked up" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], is = (name, got, wanted) => { if (got !== wanted) wrong.push(`${name}: [${got}], not [${wanted}]`); };
        \\  const errors = [], seen = (e) => { errors.push(e.error ? e.error.name : e.message); e.preventDefault(); };
        \\  addEventListener('error', seen);
        \\  const taken = () => errors.splice(0).join();
        \\  const illegal = (f) => { try { f(); return 'none'; } catch (e) { return e.constructor.name; } };
        \\  let count = 0;
        \\  const name = () => 'x-under-' + count++;
        \\  // The document makes elements of the class as it did before, from here on.
        \\  const twice = (f) => [f(), f(), f()].at(-1);
        \\  // An element with one more construction of its class in it: before super(), or after it.
        \\  const nested = () => {
        \\    const state = { n: name(), when: null, inner: null };
        \\    state.C = class extends HTMLElement {
        \\      constructor() {
        \\        const when = state.when; state.when = null;
        \\        if (when === 'before') state.inner = new state.C();
        \\        super();
        \\        if (when === 'after') state.inner = new state.C();
        \\      }
        \\    };
        \\    return state;
        \\  };
        \\  const all = (state, e) => [e === state.inner, e.localName === state.n, state.inner.localName === state.n, e instanceof state.C, state.inner instanceof state.C, e.matches(':defined'), state.inner.matches(':defined'), taken()].join();
        \\  for (const when of ['before', 'after']) {
        \\    const state = nested(), make = (f) => { state.when = when; return f(); };
        \\    customElements.define(state.n, state.C);
        \\    twice(() => new state.C());
        \\    // Nothing is on the class's construction stack: each is an element of its own.
        \\    is('new, ' + when, all(state, make(() => new state.C())), 'false,true,true,true,true,true,true,');
        \\    is('createElement, ' + when, all(state, make(() => document.createElement(state.n))), 'false,true,true,true,true,true,true,');
        \\    // An upgrade: the element on the stack is what the class's first super() gives, whoever asked; its own then finds the marker.
        \\    const t = document.createElement('template');
        \\    t.innerHTML = `<${state.n}></${state.n}>`;
        \\    const up = document.importNode(t.content, true), e = up.firstChild;
        \\    is('upgraded at once, ' + when, e instanceof state.C, true);
        \\    const late = t.content.firstChild;
        \\    is('not yet, ' + when, late.constructor.name, 'HTMLElement');
        \\    state.inner = null;
        \\    make(() => document.body.append(late));
        \\    // Which of the two finds the marker throws, and the element's upgrade has failed: the outer one, or the inner one, and with it
        \\    // the constructor that ran it.
        \\    is('the one it upgrades, ' + when, [state.inner === late, state.inner === null, late instanceof state.C, late.matches(':defined'), taken()].join(), when === 'before' ? 'true,false,true,false,TypeError' : 'false,true,true,false,TypeError');
        \\    late.remove();
        \\    is('and after it, ' + when, [twice(() => new state.C()).localName === state.n, taken()].join(), 'true,');
        \\  }
        \\  // The same class in two registries: a construction for one says so to the class's own (step 3), and to nobody after it.
        \\  if (globalThis.CustomElementRegistry && CustomElementRegistry.prototype.initialize) for (const when of ['before', 'after']) {
        \\    const state = nested(), scoped = new CustomElementRegistry();
        \\    customElements.define(state.n, state.C); scoped.define(state.n, state.C);
        \\    is('the global one, ' + when, twice(() => new state.C()).customElementRegistry === customElements, true);
        \\    for (let i = 0; i < 3; i++) {
        \\      state.when = when;
        \\      const e = document.createElement(state.n, { customElementRegistry: scoped });
        \\      is('in a scoped one, ' + when + i, [e.customElementRegistry === scoped, state.inner.customElementRegistry === scoped, e === state.inner, taken()].join(), 'true,true,false,');
        \\      is('and new after it, ' + when + i, new state.C().customElementRegistry === customElements, true);
        \\    }
        \\  }
        \\  // Another class inside it is that one's own, in the document's registry.
        \\  {
        \\    const inner = name(), outer = name();
        \\    class I extends HTMLElement {} class O extends HTMLElement { constructor() { const early = new I(); super(); this.both = [early, new I()]; } }
        \\    customElements.define(inner, I); customElements.define(outer, O);
        \\    for (const make of [() => new O(), () => document.createElement(outer)]) {
        \\      const e = twice(make);
        \\      is('another class in it', [e.localName === outer, ...e.both.map((c) => c.localName === inner && c instanceof I && c !== e)].join(), 'true,true,true');
        \\    }
        \\  }
        \\  // What is no element of the page's document, with one of the class there: the steps throw, and what they throw is the realm's.
        \\  {
        \\    const n = name();
        \\    class C extends HTMLElement {}
        \\    customElements.define(n, C);
        \\    twice(() => new C());
        \\    is('a class of the class', illegal(() => new (class extends C {})()), 'TypeError');
        \\    is('another interface', illegal(() => Reflect.construct(HTMLDivElement, [], C)), 'TypeError');
        \\    is('no class of an element', illegal(() => Reflect.construct(HTMLElement, [], class {})), 'TypeError');
        \\    is('a proxy of it', illegal(() => new (new Proxy(C, {}))()), 'TypeError');
        \\    is('a bound one', new (C.bind(null))().localName, n);
        \\    is('without new', illegal(() => HTMLElement.call(document.createElement(n))), 'TypeError');
        \\    // A class whose parent a script exchanged asks another constructor.
        \\    Object.setPrototypeOf(C, HTMLDivElement);
        \\    is('another parent', illegal(() => new C()), 'TypeError');
        \\    Object.setPrototypeOf(C, HTMLElement);
        \\    is('its own again', twice(() => new C()).localName, n);
        \\    // What its prototype inherits from is the page's to change, and the element's prototype is the class's.
        \\    Object.setPrototypeOf(C.prototype, { __proto__: HTMLElement.prototype, more: 5 });
        \\    is('what it inherits', [twice(() => new C()).more, Object.getPrototypeOf(new C()) === C.prototype].join(), '5,true');
        \\  }
        \\  // A function whose prototype a script replaces.
        \\  {
        \\    const n = name();
        \\    function F() { return Reflect.construct(HTMLElement, [], F); }
        \\    F.prototype = Object.create(HTMLElement.prototype, { which: { value: 1 } });
        \\    customElements.define(n, F);
        \\    is('its first prototype', twice(() => new F()).which, 1);
        \\    F.prototype = Object.create(HTMLElement.prototype, { which: { value: 2 } });
        \\    is('its second', twice(() => new F()).which, 2);
        \\    F.prototype = 5;
        \\    is('none', [twice(() => new F()).which, Object.getPrototypeOf(new F()) === HTMLElement.prototype, new F().localName === n].join(), ',true,true');
        \\  }
        \\  // Each is new, and the page's: nothing of the last one is in it.
        \\  {
        \\    const n = name();
        \\    class C extends HTMLElement { own = {}; }
        \\    customElements.define(n, C);
        \\    const made = [];
        \\    for (let i = 0; i < 5; i++) {
        \\      const e = new C();
        \\      is('new ' + i, [e.attributes.length, e.childNodes.length, e.parentNode, e.isConnected, e.ownerDocument === document, e.outerHTML === `<${n}></${n}>`, e.shadowRoot, made.includes(e), made.some((o) => o.own === e.own)].join(), '0,0,,false,true,true,,false,false');
        \\      e.id = 'i' + i; e.className = 'c'; e.append('text', document.createElement('b')); e.attachShadow({ mode: 'open' }); document.body.append(e);
        \\      made.push(e);
        \\    }
        \\    is('all of them', made.map((e) => e.id + e.childNodes.length + (e.shadowRoot.host === e)).join(), 'i02true,i12true,i22true,i32true,i42true');
        \\    made.forEach((e) => e.remove());
        \\  }
        \\  removeEventListener('error', seen);
        \\  return wrong.length ? wrong.length + ': ' + wrong.join('; ') : 'ok';
        \\})()
    );
}

test "a class whose frame is gone, or has another document, gives what the steps give" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], is = (name, got, wanted) => { if (got !== wanted) wrong.push(`${name}: [${got}], not [${wanted}]`); };
        \\  const twice = (f) => [f(), f(), f()].at(-1);
        \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
        \\  const F = w.eval("(class F extends HTMLElement { constructor() { super(); this.f = 1; } })");
        \\  w.customElements.define('x-frame', F);
        \\  const e = twice(() => new F());
        \\  is('the frame', [e.ownerDocument === w.document, e.f, e instanceof w.HTMLElement].join(), 'true,1,true');
        \\  // document.open() keeps the document, its registry and the definitions in it.
        \\  w.document.open(); w.document.write('<p>new</p>'); w.document.close();
        \\  is('opened again', [twice(() => new F()).ownerDocument === w.document, new F().f].join(), 'true,1');
        \\  // With the frame gone the class gives an element of the document that it had, or throws: never one of the page's.
        \\  const d = w.document;
        \\  frame.remove();
        \\  let late = null;
        \\  try { late = new F(); } catch { }
        \\  is('the frame gone', late === null || late.ownerDocument === d && late.localName === 'x-frame', true);
        \\  is('what it made', [e.f, e.localName, e instanceof F].join(), '1,x-frame,true');
        \\  return wrong.length ? wrong.length + ': ' + wrong.join('; ') : 'ok';
        \\})()
    );
}
