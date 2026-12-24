//! A plain object where a record is taken, a plain array of pairs where a sequence is: `fetch(url, { headers: { Accept: 'text/html' } })`,
//! `new URLSearchParams([['q', 'x']])` (GitHub #1097; Web IDL 3.2.23 "Records", 3.2.21 "Sequences").
//!
//! The binding asked the engine for the object's keys as an array, and of each key whether it is there and enumerable, its text, the value
//! and that one's text, each answer in a handle of its own; and an array ran as many steps for each pair. Where all of it is plain data
//! nobody can tell how it was read, so it is read in one go (v8_wrapper.cpp "PAIRS OF TEXTS").
//!
//! What this file pins:
//! - it engages, in a constructor's call with no binding entry, and for the `headers` of a request and of an answer;
//! - it gives what the steps one by one give, for every kind of key, value, object and array: the oracle is the same content behind a
//!   Proxy, whose every step the page could see;
//! - what a page can see is what it was: the order of a getter's calls, an iterator that the page put on an object, an array, on
//!   Object.prototype or on Array.prototype, and what each of them throws;
//! - texts that are made of parts, and collections in the middle of a page that makes them.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const direct_calls = [_][]const u8{
    "new Headers({ a: 'b' }).get('a') === 'b'",
    "new Headers({ 'Content-Type': 'application/json', Accept: 'text/html', 'X-Number': i }).get('x-number') === String(i)",
    "new Headers([['a', 'b'], ['c', 'd' + i]]).get('c') === 'd' + i",
    "new Headers({}).has('a') === false",
    "new Headers([]).has('a') === false",
    "new URLSearchParams({ a: '1', page: i }).get('page') === String(i)",
    "new URLSearchParams([['a', '1'], ['b', 'x y']]).get('b') === 'x y'",
    "new URLSearchParams(Object.entries({ a: 1, b: 'c' })).size === 2",
};

test "node650: pairs that are plain data are taken with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var wrong: usize = 0;
    try fixture.expectOk("new Headers(); new Headers({ a: 'b' }); new URLSearchParams(''); new URLSearchParams({ a: 'b' }); 'ok'");
    inline for (direct_calls) |body| {
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ body ++ ") k++;"));
        const entered = try fixture.bindingEntries() - entries;
        // Something may be owed at one call's return, which the generic callback pays.
        if (entered > 5) {
            std.debug.print("{s}: {d} of 100 took the generic way\n", .{ body, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: the headers of a request and of an answer are read in one go too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "if (new Request('https://a.test/', { headers: { 'X-A': 'b' + i } }).headers.get('x-a') === 'b' + i) k++;",
        "if (new Response('x', { headers: { 'X-A': 'b' + i, 'Content-Type': 'text/plain' } }).headers.get('x-a') === 'b' + i) k++;",
        "if (new Response('x', { headers: [['X-A', 'b' + i]] }).headers.get('x-a') === 'b' + i) k++;",
    }) |body| {
        const before = try fixture.counter("plain_pairs_read");
        try fixture.expectOk(comptime loopOf(body));
        errdefer std.debug.print("{s}: {d} of 100\n", .{ body, (fixture.counter("plain_pairs_read") catch 0) - before });
        try testing.expect(try fixture.counter("plain_pairs_read") - before >= 100);
    }
}

/// `told(make)`: what the object that `make` makes has, or what is thrown. `behind(init)`: the same content, each step of whose reading a
/// page could see. `takers`: who takes such an init.
const setup =
    \\globalThis.told = (make) => { try { return JSON.stringify([...make()]); } catch (e) { return e.constructor.name + ' ' + e.name; } };
    \\globalThis.behind = (init) => typeof init !== 'object' || init === null ? init : new Proxy(init, { get(target, key) { const value = Reflect.get(target, key, target); return typeof value === 'function' ? value.bind(target) : Array.isArray(target) && typeof value === 'object' && value !== null ? behind(value) : value; } });
    \\globalThis.takers = {
    \\  Headers: (init) => new Headers(init), URLSearchParams: (init) => new URLSearchParams(init),
    \\  Request: (init) => new Request('https://a.test/', { headers: init }).headers, Response: (init) => new Response(null, { headers: init }).headers,
    \\};
    \\globalThis.compare = (inits) => { const bad = [];
    \\  for (const [who, take] of Object.entries(takers)) for (const [what, make] of Object.entries(inits)) {
    \\    // The first of a realm is the generic callback's.
    \\    const said = [0, 1, 2].map(() => told(() => take(make()))), want = told(() => take(behind(make())));
    \\    if (said.some((one) => one !== want)) bad.push(`${who} of ${what}: ${said.join(' then ')} for ${want}`);
    \\  }
    \\  return bad.slice(0, 12).join('\n') || 'ok'; };
    \\'ok'
;

test "node650: pairs that are read in one go are what the steps one by one give" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\globalThis.S = Symbol('s'); globalThis.long = 'x'.repeat(5000); globalThis.part = (n) => 'part-' + n + '-and-more-of-it-' + (n * 7);
        \\compare({
        \\  'nothing': () => ({}), 'one': () => ({ a: 'b' }), 'three': () => ({ 'Content-Type': 'text/html', Accept: '*/*', 'x-y': '' }), 'in its order': () => ({ z: '1', a: '2', m: '3' }), 'two cases of one name': () => ({ a: '1', A: '2' }),
        \\  'numbers': () => ({ a: 5, b: 0, c: -7, d: 1073741823, e: -1073741824, f: 4294967296 }), 'a fraction': () => ({ a: 0.5 }), 'minus zero': () => ({ a: -0 }), 'not a number': () => ({ a: NaN }), 'a boolean': () => ({ a: true, b: false }), 'null': () => ({ a: null }), 'undefined': () => ({ a: undefined }), 'a BigInt': () => ({ a: 10n }), 'a symbol for a value': () => ({ a: S }),
        \\  'an object for a value': () => ({ a: { toString: () => 'made' } }), 'an array for a value': () => ({ a: ['x', 'y'] }), 'one that throws': () => ({ a: 'b', c: { toString() { throw new RangeError('mine'); } } }),
        \\  'an empty name': () => ({ '': 'x' }), 'a name with a space': () => ({ 'a b': 'x' }), 'spaces around a value': () => ({ a: '  b  ', c: '\tx\t' }), 'a line in a value': () => ({ a: 'x\ny' }), 'a zero in a value': () => ({ a: 'x\0y' }),
        \\  'Latin letters': () => ({ a: 'h\u00e9' }), 'a name with one': () => ({ 'h\u00e9': 'x' }), 'beyond Latin': () => ({ a: '\u65e5\u672c' }), 'half a pair': () => ({ a: '\ud800' }), 'two halves of names': () => ({ '\ud800': '1', '\udc00': '2' }),
        \\  'indexes': () => ({ 2: 'c', b: 'x', 0: 'a' }), 'a large index': () => ({ 4294967295: 'x', 4294967294: 'y' }), 'a symbol': () => ({ a: 'b', [S]: 'x' }), 'an empty one with a symbol': () => ({ [S]: 'x' }), '__proto__': () => ({ ['__proto__']: 'x', a: 'b' }), 'names of Object.prototype': () => ({ constructor: 'x', toString: 'y', length: 'z' }),
        \\  'not enumerable': () => Object.defineProperty({ a: 'b' }, 'c', { value: 'hidden', enumerable: false }), 'read only': () => Object.defineProperty({ a: 'b' }, 'c', { value: 'x', enumerable: true }), 'frozen': () => Object.freeze({ a: 'b', c: 'd' }), 'sealed': () => Object.seal({ a: 'b' }), 'an accessor': () => ({ a: 'b', get c() { return 'got'; } }), 'a deleted one': () => { const o = { a: '1', b: '2', c: '3' }; delete o.b; return o; }, 'one put back': () => { const o = { a: '1', b: '2', c: '3' }; delete o.a; o.a = '4'; return o; }, 'the last one deleted': () => { const o = { a: '1', b: '2' }; delete o.b; return o; },
        \\  'inherited': () => Object.create({ a: 'above' }, { b: { value: 'own', enumerable: true } }), 'no prototype': () => Object.assign(Object.create(null), { a: 'b' }), 'a class': () => new (class { a = 'b'; #p = 1; get c() { return 'no'; } })(), 'a class of arrays': () => new (class extends Array {})(['a', 'b'], ['c', 'd']), 'a function': () => Object.assign(() => {}, { a: 'b' }), 'a String object': () => new String('ab'), 'a Date': () => Object.assign(new Date(0), { a: 'b' }), 'arguments': () => (function () { return arguments; })(['a', 'b'], ['c', 'd']),
        \\  'many': () => Object.fromEntries(Array.from({ length: 60 }, (_, i) => ['n' + i, 'v' + i])), 'thirty': () => Object.fromEntries(Array.from({ length: 30 }, (_, i) => ['n' + i, 'v' + i])), 'a long value': () => ({ a: long, b: 'c' }), 'values made of parts': () => ({ a: part(1), b: part(2) + part(3), c: 'Bearer ' + part(4) }), 'names made of parts': () => ({ [part(5)]: 'x', ['a-' + part(6)]: 'y' }),
        \\  'no pairs': () => [], 'a pair': () => [['a', 'b']], 'pairs of one name': () => [['a', 'b'], ['a', 'c'], ['A', 'd']], 'pairs with numbers': () => [['a', 5], ['b', -1]], 'a pair of numbers': () => [[1, 2]], 'pairs of parts': () => [['a', part(7)], [part(8), 'x' + part(9)]], 'entries': () => Object.entries({ a: 1, b: 'c' }), 'a copy': () => [...new Map([['a', 'b'], ['c', 'd']])],
        \\  'a pair of one': () => [['a']], 'a pair of three': () => [['a', 'b', 'c']], 'an empty pair': () => [[]], 'texts for pairs': () => ['ab', 'cd'], 'String objects for pairs': () => [new String('ab')], 'a number for a pair': () => [5], 'null for a pair': () => [null], 'an object for a pair': () => [{ a: 'b' }], 'a Set for a pair': () => [new Set(['a', 'b'])],
        \\  'a hole': () => [, ['a', 'b']], 'a hole in a pair': () => [['a', , ]], 'a sparse one': () => { const l = [['a', 'b']]; l[5] = ['c', 'd']; return l; }, 'a fraction in a pair': () => [['a', 0.5]], 'fractions': () => [[0.5, 1.5]], 'an object in a pair': () => [['a', { toString: () => 'made' }]], 'a getter in a pair': () => [Object.defineProperty(['a', 'x'], 1, { get: () => 'got' })], 'a pair with more to it': () => [Object.assign(['a', 'b'], { more: 1 })], 'a long list': () => Array.from({ length: 60 }, (_, i) => ['n' + i, 'v' + i]),
        \\  'a Map': () => new Map([['a', 'b'], ['c', 'd']]), 'Headers': () => new Headers({ a: 'b', c: 'd' }), 'URLSearchParams': () => new URLSearchParams('a=b&a=c'), 'an iterator of its own': () => ({ a: 'no', *[Symbol.iterator]() { yield ['x', 'y']; } }), 'an iterator that is undefined': () => ({ a: 'b', [Symbol.iterator]: undefined }), 'an iterator that is no function': () => ({ a: 'b', [Symbol.iterator]: 5 }), 'a generator': () => (function* () { yield ['a', 'b']; yield ['c', 'd']; })(),
        \\  'a number': () => 5, 'a boolean for all': () => true, 'nothing at all': () => undefined,
        \\})
    );
}

test "node650: what a page can see of the reading is what it was" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    // Object.prototype that iterates, and that does no more; before one was read, and after.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(`${what}: ${got} for ${want}`); };
        \\  for (let round = 0; round < 3; round++) for (const [who, take] of Object.entries(takers)) {
        \\    for (let i = 0; i < 3; i++) is(who, told(() => take({ a: 'b' })), '[["a","b"]]');
        \\    Object.prototype[Symbol.iterator] = function* () { yield ['of', 'all']; };
        \\    is(who + ' of an object that iterates', told(() => take({ a: 'b' })), '[["of","all"]]'); is(who + ' of pairs meanwhile', told(() => take([['c', 'd']])), '[["c","d"]]');
        \\    delete Object.prototype[Symbol.iterator]; is(who + ' of one that does not', told(() => take({ a: 'b' })), '[["a","b"]]');
        \\    Object.prototype.above = 'x'; is(who + ' with something above', told(() => take({ a: 'b' })), '[["a","b"]]'); delete Object.prototype.above;
        \\  }
        \\  // The order of what a page can see: a key, its value, the next key.
        \\  for (const [who, take] of Object.entries(takers)) {
        \\    const seen = [], log = (what, value) => { seen.push(what); return value; };
        \\    take({ a: 'plain', get b() { return log('b', { toString: () => log('b as a text', '1') }); }, get c() { return log('c', '2'); } }); is(who + ': the order of getters', seen.join(), 'b,b as a text,c');
        \\    seen.length = 0; take([['a', { toString: () => log('first', '1') }], [{ toString: () => log('second', 'b') }, '2']]); is(who + ': the order of pairs', seen.join(), 'first,second');
        \\    seen.length = 0; const list = [['a', { toString() { list.push(['late', 'x']); return '1'; } }]]; is(who + ': a list that grows', told(() => take(list)), '[["a","1"],["late","x"]]');
        \\  }
        \\  // An object and an array of another realm.
        \\  const frame = document.body.appendChild(document.createElement('iframe')), w = frame.contentWindow;
        \\  for (const [who, take] of Object.entries(takers)) for (const source of ["({ a: 'b' })", "[['a', 'b']]"]) is(`${who} of a frame's ${source}`, told(() => take(w.eval(source))), '[["a","b"]]');
        \\  w.eval("Object.prototype[Symbol.iterator] = function* () { yield ['of', 'theirs']; }"); is('a frame whose objects iterate', told(() => new Headers(w.eval("({ a: 'b' })"))), '[["of","theirs"]]'); is('and this one', told(() => new Headers({ a: 'b' })), '[["a","b"]]');
        \\  frame.remove();
        \\  return bad.slice(0, 12).join('\n') || 'ok';
        \\})()
    );
    // An iterator that the page put in the place of the arrays': the last of this agent, whose arrays are asked for it from here.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], was = Array.prototype[Symbol.iterator]; let asked = 0;
        \\  Array.prototype[Symbol.iterator] = function () { asked++; return was.call(this); };
        \\  for (const [who, take] of Object.entries(takers)) { asked = 0; const said = told(() => take([['a', 'b'], ['c', 'd']])); if (said !== '[["a","b"],["c","d"]]' || asked < 3) bad.push(`${who}: ${said}, asked ${asked} times`); }
        \\  Array.prototype[Symbol.iterator] = was;
        \\  for (const [who, take] of Object.entries(takers)) if (told(() => take([['a', 'b']])) !== '[["a","b"]]') bad.push(who + ' after');
        \\  return bad.join('\n') || 'ok';
        \\})()
    );
}

test "node650: pairs are read among collections, and of an object that changes between two" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    for (0..3) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  const init = { a: 'b' }; let last = [];
            \\  for (let i = 0; i < 4000; i++) {
            \\    init.a = 'value ' + i + ' of ' + (i % 7); if (i % 3 === 0) init['more' + (i % 5)] = 'x' + i; if (i % 50 === 0) delete init['more' + (i % 5)];
            \\    const headers = new Headers(init), params = new URLSearchParams([['a', init.a], ['i', i]]); last = [last.length, i];
            \\    if (headers.get('a') !== init.a || params.get('a') !== init.a || params.get('i') !== String(i)) return `${i}: ${headers.get('a')}, ${params}`;
            \\    for (const key of Object.keys(init)) if (headers.get(key) !== init[key]) return `${i}: ${key} is ${headers.get(key)} for ${init[key]}`;
            \\  }
            \\  return 'ok';
            \\})()
        );
        try fixture.collect();
    }
}
