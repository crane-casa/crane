//! A platform object where a sequence of pairs is taken: `new Headers(headers)`, the `headers` of a request that a library adds its own to,
//! `new URLSearchParams(new FormData(form))` (GitHub #1014's list, "headers made of other headers"; Web IDL 3.2.21, 3.7.9, 3.7.10).
//!
//! The binding asked the object for its iterator, called its `next` for each pair, and went over the Array that each gave by an iterator of
//! its own: 20,000 instructions for one header. The object has its pairs, and nobody can tell that they were read there as long as nobody
//! changed a function on that way (v8_wrapper.cpp "GOING OVER A PLATFORM OBJECT").
//!
//! What this file pins:
//! - it engages, for each of the three interfaces, in a constructor's call and for the `headers` of a request and of an answer;
//! - it gives what the steps one by one give: the oracle is the same object behind a Proxy, whose every step the page could see;
//! - what a page can see is what it was: an iterator of its own on the object, on its prototype, on a prototype that it put between them, a
//!   `next` of its own on the iterators' prototype, one taken away, one put back, and an object of a frame, also of one that is gone;
//! - collections in the middle of it, and an object that changes between two reads.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const kept =
    \\globalThis.kept = new Headers({ a: 'b', 'Content-Type': 'text/html' }); globalThis.query = new URLSearchParams('a=b&c=d');
    \\globalThis.form = new FormData(); form.append('a', 'b'); form.append('c', 'd'); globalThis.first = new Request('https://a.test/', { headers: { a: 'b' } });
    \\// The first of a realm is the generic callback's.
    \\new Headers(); new URLSearchParams(''); 'ok'
;

test "node650: an object of pairs that is an argument is read at once, with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(kept);
    var wrong: usize = 0;
    inline for (.{
        "new Headers(kept).get('content-type') === 'text/html'",
        "new Headers(new Headers({ a: 'b' + i })).get('a') === 'b' + i",
        "new Headers(query).get('c') === 'd'",
        "new Headers(form).get('c') === 'd'",
        "new URLSearchParams(query).get('c') === 'd'",
        "new URLSearchParams(form).get('c') === 'd'",
        "new URLSearchParams(kept).get('a') === 'b'",
    }) |body| {
        const entries = try fixture.bindingEntries();
        const read = try fixture.counter("plain_pairs_read");
        try fixture.expectOk(comptime loopOf("if (" ++ body ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        const at_once = try fixture.counter("plain_pairs_read") - read;
        // Something may be owed at one call's return, which the generic callback pays; a collection has the functions looked at again.
        if (entered > 5 or at_once < 95) {
            std.debug.print("{s}: {d} of 100 took the generic way, and {d} were read at once\n", .{ body, entered, at_once });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: the headers that a request or an answer is given are read at once too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(kept);
    inline for (.{
        "if (new Request('https://a.test/', { headers: kept }).headers.get('a') === 'b') k++;",
        "if (new Response('x', { headers: kept }).headers.get('a') === 'b') k++;",
        "if (new Request('https://b.test/', { headers: first.headers }).headers.get('a') === 'b') k++;",
    }) |body| {
        const before = try fixture.counter("plain_pairs_read");
        try fixture.expectOk(comptime loopOf(body));
        errdefer std.debug.print("{s}: {d} of 100\n", .{ body, (fixture.counter("plain_pairs_read") catch 0) - before });
        try testing.expect(try fixture.counter("plain_pairs_read") - before >= 95);
    }
}

/// `told(make)`: what the object that `make` makes has, or what is thrown; asked with nothing that a test changes. `behind(object)`: the same
/// object, each step of whose reading a page could see. `takers`: who takes one. `compare(objects)`: each as it is, three times, and behind.
const setup =
    \\{ const each = [Headers, URLSearchParams].map((type) => [type, type.prototype.forEach]);
    \\  globalThis.told = (make) => { try {
    \\    const made = make(), pairs = []; each.find(([type]) => made instanceof type)[1].call(made, (value, name) => { pairs.push([name, value]); });
    \\    return JSON.stringify(pairs); } catch (e) { return e.constructor.name + ' ' + e.name; } }; }
    \\globalThis.behind = (object) => new Proxy(object, { get(target, key) { const value = Reflect.get(target, key, target); return typeof value === 'function' ? value.bind(target) : value; } });
    \\globalThis.takers = {
    \\  Headers: (init) => new Headers(init), URLSearchParams: (init) => new URLSearchParams(init),
    \\  Request: (init) => new Request('https://a.test/', { headers: init }).headers, Response: (init) => new Response(null, { headers: init }).headers,
    \\};
    \\globalThis.formOf = (...pairs) => { const form = new FormData(); for (const pair of pairs) form.append(...pair); return form; };
    \\globalThis.compare = (objects) => { const bad = [];
    \\  for (const [who, take] of Object.entries(takers)) for (const [what, make] of Object.entries(objects)) {
    \\    const said = [0, 1, 2].map(() => told(() => take(make()))), want = told(() => take(behind(make())));
    \\    if (said.some((one) => one !== want)) bad.push(`${who} of ${what}: ${said.join(' then ')} for ${want}`);
    \\  }
    \\  return bad.slice(0, 12).join('\n') || 'ok'; };
    \\'ok'
;

test "node650: pairs that are read of the object are what going over it gives" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\compare({
        \\  'no headers': () => new Headers(), 'one': () => new Headers({ a: 'b' }), 'out of order': () => new Headers([['z', '1'], ['a', '2'], ['M', '3']]), 'one name twice': () => new Headers([['a', '1'], ['b', '2'], ['A', '3']]),
        \\  'two cookies': () => new Headers([['set-cookie', 'a=1'], ['x', 'y'], ['Set-Cookie', 'b=2']]), 'an empty value': () => new Headers({ a: '' }), 'Latin letters': () => new Headers({ a: 'h\u00e9' }), 'many': () => new Headers(Array.from({ length: 60 }, (_, i) => ['n' + i, 'v' + i])), 'thirty-two': () => new Headers(Array.from({ length: 32 }, (_, i) => ['n' + i, 'v' + i])),
        \\  'an answer\'s': () => new Response('x', { headers: { b: '1' } }).headers, 'a request\'s': () => new Request('https://a.test/', { method: 'POST', body: 'x', headers: { b: '1' } }).headers, 'one that was changed': () => { const h = new Headers({ a: '1', b: '2' }); [...h]; h.append('a', '3'); h.delete('b'); h.set('c', '4'); return h; },
        \\  'no query': () => new URLSearchParams(), 'a query': () => new URLSearchParams('b=1&a=2&b=3'), 'a query of names that are none': () => new URLSearchParams('a b=1'), 'a query of any letters': () => new URLSearchParams([['a', '\u65e5\u672c'], ['h\u00e9', '\ud83d\ude00']]), 'a query of Latin letters': () => new URLSearchParams([['a', 'h\u00e9']]), 'an empty name': () => new URLSearchParams('=x'), 'a URL\'s': () => new URL('https://a.test/?q=x&r=y').searchParams,
        \\  'no form': () => new FormData(), 'a form': () => formOf(['b', '1'], ['a', '2'], ['b', '3']), 'a form with a file': () => formOf(['a', '1'], ['f', new Blob(['x']), 'x.txt']), 'a form of any letters': () => formOf(['a', '\u65e5\u672c']), 'a form of many': () => formOf(...Array.from({ length: 40 }, (_, i) => ['n' + i, 'v' + i])),
        \\  'one with a property': () => Object.assign(new Headers({ a: 'b' }), { x: 1 }), 'one with an index': () => Object.assign(new Headers({ a: 'b' }), { 0: 1 }), 'a class of headers': () => new (class extends Headers {})({ a: 'b' }), 'a class that iterates': () => new (class extends Headers { *[Symbol.iterator]() { yield ['of', 'mine']; } })({ a: 'b' }), 'one that iterates': () => Object.assign(new Headers({ a: 'b' }), { *[Symbol.iterator]() { yield ['x', 'y']; } }),
        \\  'one frozen': () => Object.freeze(new Headers({ a: 'b' })), 'an iterator': () => new Headers({ a: 'b' }).entries(), 'an iterator that began': () => { const it = new Headers({ a: 'b', c: 'd' }).entries(); it.next(); return it; }, 'keys': () => new Headers({ ab: 'b' }).keys(),
        \\})
    );
}

test "node650: what a page can see of going over an object is what it was" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(`${what}: ${got} for ${want}`); };
        \\  const makes = { Headers: () => new Headers([['a', 'b'], ['c', 'd']]), URLSearchParams: () => new URLSearchParams('a=b&c=d'), FormData: () => formOf(['a', 'b'], ['c', 'd']) };
        \\  const pairs = '[["a","b"],["c","d"]]';
        \\  for (let round = 0; round < 3; round++) for (const [what, make] of Object.entries(makes)) for (const [who, take] of Object.entries(takers)) {
        \\    const of = (how) => `${round}: ${who} of a ${what} ${how}`, prototype = globalThis[what].prototype, object = make(), read = () => told(() => take(object));
        \\    for (let i = 0; i < 3; i++) is(of('as it is'), read(), pairs);
        \\    // On its prototype: another function, none, an accessor, and the own one again.
        \\    const was = Object.getOwnPropertyDescriptor(prototype, Symbol.iterator); let calls = 0;
        \\    prototype[Symbol.iterator] = function () { calls++; return was.value.call(this); }; is(of('whose prototype has another iterator'), read(), pairs); is(of('...asked'), calls, 1);
        \\    prototype[Symbol.iterator] = function* () { yield ['of', 'mine']; }; is(of('... of its own pairs'), read(), '[["of","mine"]]');
        \\    delete prototype[Symbol.iterator]; is(of('with none, whose own properties are a record'), read(), '[]');
        \\    Object.defineProperty(prototype, Symbol.iterator, { get() { calls++; return was.value; }, configurable: true }); calls = 0; is(of('whose iterator is read by a getter'), read(), pairs); is(of('...asked'), calls, 1);
        \\    Object.defineProperty(prototype, Symbol.iterator, was); for (let i = 0; i < 3; i++) is(of('put back'), read(), pairs);
        \\    // What is called `entries` is no step of it.
        \\    const entries = prototype.entries; prototype.entries = function* () { yield ['no', 'step']; }; is(of('with other entries'), read(), pairs); prototype.entries = entries;
        \\    // On the prototype of its iterators.
        \\    const iterators = Object.getPrototypeOf(make()[Symbol.iterator]()), next = iterators.next; let steps = 0;
        \\    iterators.next = function () { steps++; return next.call(this); }; is(of('whose iterators step otherwise'), read(), pairs); is(of('...stepped'), steps, 3);
        \\    iterators.next = function () { steps++; const step = next.call(this); return step.done ? step : { value: [step.value[0], 'x'], done: false }; }; is(of('... and give something else'), read(), '[["a","x"],["c","x"]]');
        \\    delete iterators.next; is(of('whose iterators have no next'), read(), 'TypeError TypeError');
        \\    iterators.next = next; for (let i = 0; i < 3; i++) is(of('whose iterators step again'), read(), pairs);
        \\    // Another prototype, one between, and none.
        \\    Object.setPrototypeOf(object, Object.create(prototype, { [Symbol.iterator]: { value: function* () { yield ['from', 'between']; } } })); is(of('with a prototype between'), read(), '[["from","between"]]');
        \\    Object.setPrototypeOf(object, Object.create(prototype)); is(of('with one that has nothing'), read(), pairs); Object.setPrototypeOf(object, null); is(of('with none'), read(), '[]');
        \\    Object.setPrototypeOf(object, prototype); is(of('with its own again'), read(), pairs);
        \\    object[Symbol.iterator] = function* () { yield ['own', '1']; }; is(of('that has an iterator'), read(), '[["own","1"]]'); delete object[Symbol.iterator]; is(of('that has none'), read(), pairs);
        \\  }
        \\  // Of a frame, whose prototypes are its own.
        \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
        \\  const theirs = w.eval("new Headers({ a: 'b' })");
        \\  for (let i = 0; i < 3; i++) for (const [who, take] of Object.entries(takers)) is(`${who} of a frame's`, told(() => take(theirs)), '[["a","b"]]');
        \\  Headers.prototype.mine = 1; w.eval("Headers.prototype[Symbol.iterator] = function* () { yield ['of', 'theirs']; }"); is('of a frame that iterates otherwise', told(() => new Headers(theirs)), '[["of","theirs"]]'); is('and of this page', told(() => new Headers(new Headers({ a: 'b' }))), '[["a","b"]]');
        \\  delete Headers.prototype.mine; const later = w.eval("Headers.prototype[Symbol.iterator] = Headers.prototype.entries; new Headers({ a: 'b' })"); is('of a frame', told(() => new Headers(later)), '[["a","b"]]'); frame.remove();
        \\  const gone = told(() => new Headers(later)); is('of a frame that is gone', gone, told(() => new Headers(behind(later))));
        \\  return bad.slice(0, 12).join('\n') || 'ok';
        \\})()
    );
    // An iterator that the page put in the place of the arrays': each pair is asked for it from here.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], was = Array.prototype[Symbol.iterator]; let asked = 0;
        \\  const headers = new Headers([['a', 'b'], ['c', 'd']]);
        \\  Array.prototype[Symbol.iterator] = function () { asked++; return was.call(this); };
        \\  for (const [who, take] of Object.entries(takers)) { asked = 0; const made = take(headers), times = asked; const said = told(() => made); if (said !== '[["a","b"],["c","d"]]' || times !== 2) bad.push(`${who}: ${said}, asked ${times} times`); }
        \\  Array.prototype[Symbol.iterator] = was;
        \\  for (const [who, take] of Object.entries(takers)) if (told(() => take(headers)) !== '[["a","b"],["c","d"]]') bad.push(who + ' after');
        \\  return bad.join('\n') || 'ok';
        \\})()
    );
}

test "node650: objects of pairs are read among collections, and while they change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    for (0..3) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  const from = new Headers(), form = new FormData(); globalThis.last = [];
            \\  for (let i = 0; i < 4000; i++) {
            \\    from.set('a', 'value ' + i); if (i % 3 === 0) from.append('more', 'x' + (i % 11)); if (i % 40 === 0) from.delete('more');
            \\    form.set('a', 'field ' + i); if (i % 5 === 0) form.append('b' + (i % 7), String(i)); if (i % 60 === 0) form.delete('b' + (i % 7));
            \\    const headers = new Headers(from), query = new URLSearchParams(form); last = [last.length, i];
            \\    if (headers.get('a') !== 'value ' + i || headers.get('more') !== from.get('more')) return `${i}: ${headers.get('a')}, ${headers.get('more')} for ${from.get('more')}`;
            \\    if (query.get('a') !== 'field ' + i || query.size !== [...form.keys()].length) return `${i}: ${query}`;
            \\  }
            \\  return 'ok';
            \\})()
        );
        try fixture.collect();
    }
}
