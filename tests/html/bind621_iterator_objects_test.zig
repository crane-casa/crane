//! GitHub #828 (lane bind621): a default iterator object - `new URLSearchParams(...).entries()`, `headers.keys()`, `for (const entry of
//! formData)` - and the set and map iterators of a setlike and a maplike interface keep their target, kind and place in the engine
//! (WebIDL 3.7.10 "default iterator objects": internal slots), and show script nothing.
//!
//! They were properties of the iterator, by name: `Object.keys(params.entries())` was `_index,_kind,_iterType,_target,_isPairIterator`, and a
//! page that wrote `iterator._index = 1` moved it. A step read five of them and wrote one, 34,000 instructions; Chrome's is 1,400.
//!
//! - no iterator has a property of its own, and what a page writes on one moves nothing;
//! - each step's result is a new object of `value` and `done`, in that order, and an entry a new Array;
//! - a step sees the pairs as they are then: added, removed, after the last;
//! - `next` is its interface's own: every other `this` is a TypeError;
//! - its members are what WebIDL says of the prototype object, and a set's and a map's iterators inherit from JavaScript's own;
//! - what a forEach callback throws is reported where it was thrown. All of it checked in Chrome 160 too, which differs in one thing: its
//!   results list `done` before `value`, and ECMA-262 7.4.14 CreateIteratorResultObject defines `value` first.
const std = @import("std");
const testing = std.testing;
const Fixture = @import("bind621_page.zig").Fixture;

/// `made`: a new object of each interface with an iterable, setlike or maplike declaration a page can make, and what is in it.
const makers =
    \\globalThis.make = {
    \\  URLSearchParams: () => new URLSearchParams('a=1&b=2&c=3'), Headers: () => new Headers([['a', '1'], ['b', '2'], ['c', '3']]),
    \\  FormData: () => { const f = new FormData(); for (const [k, v] of [['a', '1'], ['b', '2'], ['c', '3']]) f.append(k, v); return f; },
    \\  StylePropertyMapReadOnly: () => { const e = document.createElement('p'); e.style.cssText = 'color: red; top: 1px; left: 2px'; return e.attributeStyleMap; },
    \\  Highlight: () => { const h = new Highlight(); for (let i = 0; i < 3; i++) h.add(document.createRange()); return h; },
    \\  HighlightRegistry: () => { CSS.highlights.clear(); for (const n of ['a', 'b', 'c']) CSS.highlights.set(n, new Highlight()); return CSS.highlights; },
    \\};
    \\'ok'
;

test "a default iterator object has no property of its own, and what a page writes on one moves nothing" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(makers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  for (const [name, target] of Object.entries(make)) for (const method of ['entries', 'keys', 'values', Symbol.iterator]) {
        \\    const what = name + ' ' + String(method), it = target()[method](); let steps = 0;
        \\    if (Reflect.ownKeys(it).length !== 0) bad.push(what + ' has ' + Reflect.ownKeys(it).map(String).join());
        \\    for (const key of ['_index', '_kind', '_iterType', '_target', '_isPairIterator', '_pairs', 'length', 'value', 'done']) { if (key in it) bad.push(what + ': ' + key + ' is in it'); it[key] = 2; }
        \\    while (!it.next().done && steps < 9) steps++;
        \\    if (steps !== 3) bad.push(what + ' takes ' + steps + ' steps after a page wrote on it');
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "a step's result is a new object of value and done, and an entry a new Array of the pair" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(makers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], plain = (what, r) => {
        \\    if (Object.getPrototypeOf(r) !== Object.prototype || Object.keys(r).join() !== 'value,done') bad.push(what + ': ' + Object.keys(r).join());
        \\    for (const d of Object.values(Object.getOwnPropertyDescriptors(r))) if (!d.writable || !d.enumerable || !d.configurable) bad.push(what + ': its properties');
        \\  };
        \\  for (const [name, target] of Object.entries(make)) {
        \\    const object = target(), entries = object.entries(), again = object.entries(), keys = object.keys(), values = object.values(); let last;
        \\    for (let i = 0; i < 3; i++) {
        \\      const e = entries.next(), f = again.next(), k = keys.next(), v = values.next(); for (const r of [e, f, k, v]) { plain(name, r); if (r.done !== false) bad.push(name + ': done at ' + i); }
        \\      if (!Array.isArray(e.value) || Object.getPrototypeOf(e.value) !== Array.prototype || e.value.length !== 2 || Object.keys(e.value).join() !== '0,1') bad.push(name + ': an entry that is ' + e.value);
        \\      if (e === f || e === last || e.value === f.value) bad.push(name + ': a result given twice'); last = e;
        \\      if (e.value[0] !== k.value || f.value[0] !== k.value) bad.push(name + ': another key ' + e.value[0]);
        \\      if (name !== 'StylePropertyMapReadOnly' && e.value[1] !== v.value) bad.push(name + ': another value ' + v.value);
        \\      e.value[0] = 'changed'; e.value.length = 0;
        \\    }
        \\    for (const it of [entries, keys, values]) for (let i = 0; i < 2; i++) { const end = it.next(); plain(name, end); if (end.done !== true || end.value !== undefined) bad.push(name + ': an end that is ' + end.value); }
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "a step sees the pairs as they are then" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const p = new URLSearchParams('a=1&b=2&c=3'), seen = []; for (const [k, v] of p) { seen.push(k + v); if (k === 'a') p.delete('b'); if (k === 'c' && v === '3') p.append('d', '4'); } is('deleted and appended', seen.join(), 'a1,c3,d4');
        \\  const it = p.keys(); while (!it.next().done); is('at its end', it.next().done, true); p.append('e', '5'); is('one more after the end', JSON.stringify(it.next()), '{"value":"e","done":false}'); is('and its end', it.next().done, true);
        \\  const first = p.entries(); first.next(); p.delete('a'); is('the first one gone', first.next().value.join(), 'd,4');
        \\  const u = new URL('http://a.test/?x=1&y=2'), of = u.searchParams.values(); of.next(); u.search = '?p=7&q=8&r=9'; is("after its url's search", of.next().value + of.next().value + of.next().done, '89true');
        \\  const h = new Headers({ b: '2' }), names = h.keys(); is('a header', names.next().value, 'b'); h.append('a', '1'); is('sorted anew', names.next().value, 'b'); h.append('Set-Cookie', 'x=1'); h.append('set-cookie', 'y=2'); is('two cookies', [...h].join(' '), 'a,1 b,2 set-cookie,x=1 set-cookie,y=2');
        \\  const f = new FormData(), file = new File(['x'], 'f'); f.append('one', '1'); f.append('two', file); const values = [...f.values()]; is('a file', values[1] === file && f.get('two') === file, true); is('of the entries', [...f].map(([k, v]) => k + ':' + (v.name || v)).join(), 'one:1,two:f');
        \\  const s = new Highlight(), [a, b, c] = [0, 0, 0].map(() => document.createRange()); s.add(a); s.add(b); const got = []; for (const r of s) { got.push(r === a ? 'a' : r === b ? 'b' : 'c'); if (r === a) s.delete(b); if (got.length === 1) s.add(c); } is('a set', got.join(), 'a,c');
        \\  const done = s.values(); while (!done.next().done); s.add(b); is('a set iterator that ended', done.next().done, true);
        \\  is('characters', [...new URLSearchParams('k=%C3%A9&%F0%9F%98%80=x')].join(), 'k,\u00e9,\u{1f600},x'); is('a long value', [...new URLSearchParams('k=' + 'v'.repeat(5000))][0][1].length, 5000); is('none', [...new URLSearchParams()].length, 0);
        \\  const each = []; p.forEach(function (value, key, object) { each.push(key + value + (object === p) + this.x); }, { x: 0 }); is('forEach', each.join(), 'c3true0,d4true0,e5true0');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "next is its interface's own, and its prototype object is WebIDL's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(makers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], base = Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]())), protos = new Set();
        \\  const throws = (what, f, type = TypeError) => { let threw; try { f(); } catch (e) { threw = e; } if (!(threw instanceof type)) bad.push(what + ' threw ' + threw); };
        \\  for (const [name, target] of Object.entries(make)) {
        \\    const it = target().entries(), proto = Object.getPrototypeOf(it), tag = Object.getOwnPropertyDescriptor(proto, Symbol.toStringTag), d = Object.getOwnPropertyDescriptor(proto, 'next'); protos.add(proto);
        \\    if (Object.getPrototypeOf(target().keys()) !== proto || Object.getPrototypeOf(target()[Symbol.iterator]()) !== proto) bad.push(name + ': two prototypes');
        \\    const own = name === 'Highlight' ? new Set() : name === 'HighlightRegistry' ? new Map() : undefined;
        \\    if (own) { if (!Object.getPrototypeOf(own.values()).isPrototypeOf(it) || typeof it.next !== 'function' || it[Symbol.iterator]() !== it) bad.push(name + ": not of JavaScript's own"); continue; }
        \\    if (Object.getPrototypeOf(proto) !== base) bad.push(name + ': its parent'); if (tag.value !== name + ' Iterator' || tag.writable || tag.enumerable || !tag.configurable || String(it) !== '[object ' + name + ' Iterator]') bad.push(name + ': its tag');
        \\    if (!d.writable || !d.enumerable || !d.configurable || d.value.name !== 'next' || d.value.length !== 0) bad.push(name + ': next'); if (it[Symbol.iterator]() !== it) bad.push(name + ': its own iterator');
        \\    for (const other of [undefined, null, 1, {}, proto, Object.create(it), new Proxy(it, {}), target(), [][Symbol.iterator](), new Map().entries()]) throws(name + ' next', () => d.value.call(other));
        \\    throws(name + ' of an other', () => d.value.call(name === 'Headers' ? new URLSearchParams('a').entries() : new Headers({ a: 'b' }).entries())); throws(name + ' as a constructor', () => new d.value());
        \\    if (d.value.call(target().keys()).done !== false) bad.push(name + ': called on another of its own');
        \\    for (const method of ['entries', 'keys', 'values', 'forEach']) throws(name + '.' + method, () => target()[method].call({}, () => {}));
        \\  }
        \\  if (protos.size !== Object.keys(make).length) bad.push('a prototype of two interfaces'); const wrong = new URLSearchParams('a=1'); throws('forEach of nothing', () => wrong.forEach()); class E extends Error {} throws('what a callback throws', () => wrong.forEach(() => { throw new E(); }), E);
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "what a forEach callback throws is reported where it was thrown" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(makers);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], events = new EventTarget(), run = new Function('list', 'list.forEach(() => {\n  throw 1;\n});'); let at;
        \\  addEventListener('error', (e) => { at.push(e.lineno + ':' + e.colno); e.preventDefault(); });
        \\  const place = (list) => { at = []; events.addEventListener('x', () => run(list), { once: true }); events.dispatchEvent(new Event('x')); return at.join(); };
        \\  const want = place([1]); if (!/^\d+:\d+$/.test(want)) bad.push('an Array: ' + want);
        \\  for (const [name, target] of Object.entries(make)) { const got = place(target()); if (got !== want) bad.push(name + ': ' + got + ', not ' + want); }
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
}

test "an iterator keeps what it iterates, and what nothing keeps goes with it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.kept = Array.from({ length: 40 }, (_, i) => new URLSearchParams('n=' + i + '&m=x').entries()); kept.forEach((it) => it.next()); globalThis.ref = new WeakRef(new URLSearchParams('a=1')); globalThis.of = ref.deref().keys(); globalThis.free = []; for (let i = 0; i < 50; i++) { const p = new URLSearchParams('a=1'); p.entries().next(); free.push(new WeakRef(p)); } 'ok'");
    for (0..2) |_| try fixture.collect();
    try fixture.expectOk("kept.every((it) => it.next().value.join() === 'm,x' && it.next().done) && ref.deref() !== undefined && of.next().value === 'a' ? 'ok' : 'a target is gone'");
    try fixture.expectOk("free.filter((r) => r.deref() !== undefined).length < 5 ? 'ok' : 'targets nothing keeps: ' + free.filter((r) => r.deref() !== undefined).length");
}
