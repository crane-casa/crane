//! `structuredClone(value)` of plain data is made of the value itself, and not of a record of bytes (GitHub #2044; HTML 2.7.10; v8_wrapper.cpp "PLAIN DATA, CLONED
//! WHERE IT IS").
//!
//! - It engages for the state of an app, for arrays, for Blobs and Files (`plain_clones`), and says no to what is not plain.
//! - The clone is the one that the record gives. The oracle is `structuredClone(value, { transfer: [a buffer] })`, which has to go through the record: random values
//!   with objects in two places, cycles, holes, frozen ones, accessors, symbols, classes, numbers of each kind. Compared are the members, their order and what may
//!   be done with them, the prototypes, the holes and which object is which.
//! - Whether it engages is not the page's to say: what the engine is asked once is asked of objects that no page has a part in.
//! - The clone is its own: what is written into it is not in the value, nor the other way round.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;

const plain = [_][]const u8{
    "structuredClone({ a: i, b: 'two', c: true, d: null, e: undefined }).a === i",
    "structuredClone([1, 2, 3]).length === 3",
    "structuredClone(['a', { b: i }])[1].b === i",
    "structuredClone({ price: i + 0.5 }).price === i + 0.5",
    "structuredClone([0.5, i])[1] === i",
    "structuredClone({ user: { id: i, roles: ['a', 'b'] }, items: [{ id: 1, done: false }, { id: 2, done: true }], at: new Date(i) }).items[1].id === 2",
    "structuredClone({ b: new Blob(['x' + i]), f: new File(['y'], 'n' + i) }).f.name === 'n' + i",
    "structuredClone(new Date(i)).getTime() === i",
    "structuredClone(Object.freeze({ a: i })).a === i",
};

const others = [_][]const u8{
    "structuredClone(new Map([[i, 1]])).get(i) === 1",
    "structuredClone({ get a() { return i; } }).a === i",
    "structuredClone(new Uint8Array([1, 2]))[1] === 2",
    "structuredClone({ a: new Set([1]) }).a.size === 1",
    "structuredClone(new (class { a = 1; })()).a === 1",
    "structuredClone({ 0: 'x', a: 1 })[0] === 'x'",
};

test "structuredClone of plain data writes no record" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{ plain, others }, .{ 100, 0 }) |bodies, clones| inline for (bodies) |body| {
        const before = try fixture.counter("plain_clones");
        try fixture.expectOk(comptime bind621_page.loopOf("if (" ++ body ++ ") k++;"));
        errdefer std.debug.print("{s}\n", .{body});
        try testing.expectEqual(@as(i64, clones), try fixture.counter("plain_clones") - before);
    };
}

/// A page that did `made` before its first clone: `kept[0]` and what it makes then have their clones, `clones` of them made where they are, or whichever way.
///
/// V8 has one tree of shapes for all objects that begin alike, so a shape that the page made says of `a` what the page's objects have there.
fn clonesAfter(comptime made: []const u8, clones: ?i64) !void {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(made ++ "; 'ok'");
    const before = try fixture.counter("plain_clones");
    try fixture.expectOk(
        \\(() => { const a = { price: 1.5, of: { a: 2.5 } }, b = structuredClone(a), c = structuredClone(kept[0]); b.price = 3.5; b.of.a = 4.5;
        \\  return a.price === 1.5 && a.of.a === 2.5 && c !== kept[0] && JSON.stringify(c) === JSON.stringify(kept[0]) ? 'ok' : JSON.stringify([a, b, c]); })()
    );
    if (clones) |wanted| try testing.expectEqual(wanted, try fixture.counter("plain_clones") - before);
}

test "a page that had objects in a, b and c has its plain data cloned where it is" {
    try clonesAfter("globalThis.kept = [{ a: {}, b: {}, view: {} }, { a: 'x', b: 1.5, c: {} }, { a: 1, b: null, c: 2.5 }]", 2);
}

test "a page that had an object or a text in a has its plain data cloned where it is" {
    try clonesAfter("globalThis.kept = [{ a: {} }, { a: 'x' }, { a: 1.5 }, Object.freeze({ a: 1 }), Object.create({ a: 1 }), Object.freeze(['a'])]", 2);
}

// (V8 keeps 1,536 shapes below one, and changes an object below that in other ways than usual: the engine may answer that it does not know.)
test "a page with more shapes than V8 keeps has the clones that it should" {
    try clonesAfter("globalThis.kept = []; for (let k = 0; k < 1700; k++) kept.push(JSON.parse(`{\"k${k}\":1}`), JSON.parse(`{\"k${k}\":1,\"b\":2,\"c\":3}`), Object.assign({}, { ['k' + k]: 1 }))", null);
}

/// `same(a, b)`: '' where the two graphs are one graph twice, and else the place where they are not.
const setup =
    \\globalThis.same = (a, b) => { const of = new Map(), to = new Map();
    \\  const walk = (a, b, where) => {
    \\    if (typeof a !== 'object' || a === null) return Object.is(a, b) ? '' : `${where}: ${String(a)} and ${String(b)}`;
    \\    if (typeof b !== 'object' || b === null) return where + ': an object and none'; if (of.has(a) || to.has(b)) return of.get(a) === b && to.get(b) === a ? '' : where + ': another object'; of.set(a, b); to.set(b, a);
    \\    if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return where + ': another prototype'; if (Object.isExtensible(a) !== Object.isExtensible(b)) return where + ': extensible';
    \\    if (a instanceof Date && a.getTime() !== b.getTime() && !(isNaN(a) && isNaN(b))) return where + ': another time'; if (a instanceof Blob && (a.size !== b.size || a.type !== b.type || a.name !== b.name || a.lastModified !== b.lastModified)) return where + ': another Blob';
    \\    if (a instanceof Map || a instanceof Set) return walk([...a], [...b], where + '[[]]'); if (ArrayBuffer.isView(a)) return String(a) === String(b) ? '' : where + ': other bytes'; if (a instanceof String && String(a) !== String(b)) return where + ': another text';
    \\    const keys = Reflect.ownKeys(a), theirs = Reflect.ownKeys(b); if (keys.length !== theirs.length || keys.some((k, i) => k !== theirs[i])) return `${where}: ${keys.map(String)} and ${theirs.map(String)}`;
    \\    for (const k of keys) { const x = Object.getOwnPropertyDescriptor(a, k), y = Object.getOwnPropertyDescriptor(b, k); if (x.writable !== y.writable || x.enumerable !== y.enumerable || x.configurable !== y.configurable || !x.get !== !y.get) return `${where}.${String(k)}: another kind`; const said = walk(x.value, y.value, where + '.' + String(k)); if (said) return said; }
    \\    return ''; };
    \\  return walk(a, b, 'value'); };
    \\globalThis.byRecord = (value) => structuredClone(value, { transfer: [new ArrayBuffer(1)] });
    \\globalThis.both = (make) => { const value = make(), told = (f) => { try { return [f(value)]; } catch (e) { return e.name; } }, here = told(structuredClone), there = told(byRecord);
    \\  if (typeof here === 'string' || typeof there === 'string') return here === there ? '' : `${here} and ${there}`; return same(here[0], there[0]); };
    \\'ok'
;

test "each kind of value has the clone that its record gives" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\(() => { const S = Symbol('s'), long = 'x'.repeat(5000), frame = document.body.appendChild(document.createElement('iframe')).contentWindow; class Mine { a = 1; #p = 2; } class Stamp extends (function (o) { return o; }) { #q = 1; }
        \\  const values = {
        \\    'nothing': () => ({}), 'an empty array': () => [], 'texts': () => ({ a: 'b', '': 'x', 'h\u00e9': '\u65e5', c: long + long }), 'numbers': () => ({ a: 1, b: -0, c: 1.5, d: NaN, e: Infinity, f: 2 ** 31, g: -(2 ** 30), h: 10n }), 'a whole number in a box': () => { const o = { a: 1.5 }; o.a = 2; return o; },
        \\    'a primitive': () => 5, 'a text': () => 'ab', 'null': () => null, 'nothing at all': () => undefined, 'a symbol': () => S, 'a function': () => () => 1, 'a function in it': () => ({ a: 1, b: { c() {} } }), 'a symbol in it': () => ({ a: [S] }),
        \\    'arrays': () => [[1, 2], [1.5, 2], ['a', 1, null], [, 1], [1.5, , 2], ['a', , ], new Array(5), Array(3).fill(0.5)], 'a sparse one': () => { const a = [1]; a[5000] = 2; return a; }, 'a longer one': () => { const a = [1, 2]; a.length = 9; return a; }, 'more to it': () => Object.assign([1], { more: 2 }), 'frozen arrays': () => [Object.freeze([1]), Object.freeze(['a']), Object.seal([1.5]), Object.preventExtensions([{}])], 'a length that stays': () => Object.defineProperty([1, 2], 'length', { writable: false }), 'a class of arrays': () => new (class extends Array {})(1, 2, 3), 'accessor items': () => Object.defineProperty([1, 2], 1, { get: () => 5, enumerable: true }),
        \\    'one object twice': () => { const o = { a: 1 }; return { b: o, c: o, d: [o, o] }; }, 'itself': () => { const o = { a: 1 }; o.me = o; return o; }, 'an array in itself': () => { const a = [1]; a.push(a, { a }); return a; }, 'two in each other': () => { const a = { n: 1.5 }, b = { a }; a.b = b; return [a, b]; }, 'one frozen in a cycle': () => { const a = { n: 1 }; a.b = { a }; Object.freeze(a); return a; },
        \\    'frozen': () => Object.freeze({ a: 1, b: { c: 2 } }), 'sealed': () => Object.seal({ a: 1 }), 'no more members': () => Object.preventExtensions({ a: 1, b: 1.5 }), 'a member that stays': () => Object.defineProperty({ a: 1 }, 'b', { value: 2, enumerable: true }), 'a hidden member': () => Object.defineProperty({ a: 1 }, 'b', { value: 2 }), 'a getter': () => ({ a: 1, get b() { return this.a + 1; } }), 'a member named by a symbol': () => ({ a: 1, [S]: 2 }), 'members by index': () => ({ 2: 'c', 0: 'a', b: 'x' }), '__proto__': () => ({ ['__proto__']: { a: 1 }, b: 2 }), 'one that is gone': () => { const o = { a: 1, b: 2, c: 3 }; delete o.a; o.a = 4; return o; }, 'the last one gone': () => { const o = { a: 1, b: { c: 1 } }; delete o.b; return o; }, 'many': () => Object.fromEntries(Array.from({ length: 200 }, (_, i) => ['n' + i, i % 3 ? i : { i }])),
        \\    'a class': () => new Mine(), 'a private name on a plain one': () => { const o = { a: 1 }; new Stamp(o); return o; }, 'no prototype': () => Object.assign(Object.create(null), { a: 1 }), 'inherits': () => Object.create({ a: 1 }, { b: { value: 2, enumerable: true, writable: true, configurable: true } }), 'a prototype': () => { const o = { a: 1, b: 'x' }; Object.create(o).a; return o; }, 'the realm\'s own': () => ({ o: Object.prototype }), 'arguments': () => (function () { return arguments; })(1, 2),
        \\    'dates': () => [new Date(5), new Date(NaN), Object.assign(new Date(6), { more: 1 })], 'collections': () => ({ m: new Map([['a', { b: 1 }]]), s: new Set([1, 'x']) }), 'bytes': () => ({ a: new Uint8Array([1, 2]) }), 'boxed': () => [new String('ab'), new Number(5)], 'an error': () => ({ e: new RangeError('mine') }), 'a RegExp': () => ({ r: /a/g }), 'a Proxy': () => ({ p: new Proxy({}, {}) }),
        \\    'Blobs': () => { const b = new Blob(['abc'], { type: 'a/b' }); return [b, b, new File([b], 'n', { lastModified: 7, type: 'c/d' }), b.slice(1)]; }, 'a rectangle': () => ({ r: new DOMRect(1, 2, 3, 4), p: new DOMPoint(5) }), 'a node': () => ({ n: document.body }), 'a window': () => ({ w: window }), 'a picture\'s data': () => ({ d: new ImageData(2, 2) }),
        \\    'a frame\'s': () => frame.eval('({ a: 1, b: [2, { c: 3 }] })'), 'a frame\'s in one of ours': () => ({ x: frame.eval('[1, 2]') }), 'deep': () => { let o = { end: 1 }; for (let i = 0; i < 200; i++) o = { o }; return o; }, 'wide': () => Array.from({ length: 3000 }, (_, i) => ({ i })), 'very wide': () => Array.from({ length: 20000 }, (_, i) => 'x' + i), 'an app': () => ({ user: { id: 7, name: 'n', last: null }, items: Array.from({ length: 40 }, (_, i) => ({ id: i, price: i * 1.5, tags: ['x', 'y'], at: new Date(i) })), filter: { text: '' } }),
        \\  };
        \\  const bad = []; for (const [what, make] of Object.entries(values)) for (let i = 0; i < 3; i++) { const said = both(make); if (said) { bad.push(what + ': ' + said); break; } }
        \\  // The clone is its own.
        \\  const is = (what, yes) => { if (!yes) bad.push(what); }, from = { a: 1.5, b: { c: 2.5 }, l: [1.5, 2], t: ['x', 'y'] }, to = structuredClone(from); to.a = 9.5; to.b.c += 1; to.l[0] = 7.5; to.t[1] = 'z'; to.more = 1; from.b.c = 5.5;
        \\  is('the value', JSON.stringify(from) === '{"a":1.5,"b":{"c":5.5},"l":[1.5,2],"t":["x","y"]}'); is('its clone', JSON.stringify(to) === '{"a":9.5,"b":{"c":3.5},"l":[7.5,2],"t":["x","z"],"more":1}');
        \\  const literal = () => ['a', 'b', 'c'], first = structuredClone(literal()); first[0] = 'q'; is('a literal\'s next array', literal()[0] === 'a');
        \\  // What a page puts on the prototypes is neither run nor taken along.
        \\  let ran = 0; Object.defineProperty(Object.prototype, 'x', { set() { ran++; }, get() { ran++; }, configurable: true }); Object.defineProperty(Array.prototype, 0, { set() { ran++; }, configurable: true });
        \\  const own = Object.defineProperty({ y: [{ z: 1 }] }, 'x', { value: { w: 1 }, enumerable: true, writable: true, configurable: true }), cloned = structuredClone(own); delete Object.prototype.x; delete Array.prototype[0]; is('a setter ran', ran === 0 && cloned.x.w === 1 && cloned.y[0].z === 1);
        \\  return bad.slice(0, 12).join('\n') || 'ok'; })()
    );
}

/// `walk(seed)`: random graphs of up to some forty objects.
const random_values =
    \\globalThis.walk = (seed) => { const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)], S = Symbol('s');
    \\  for (let round = 0; round < 60; round++) { const made = []; const odd = next(3) === 0;
    \\    const value = (d) => { const kind = next(odd ? 26 : 20); if (kind < 7) return one([1, 0, -5, 'text', '', 'a' + next(9), true, null, undefined, 1.5, -0, NaN, 2 ** 40, 7n]); if (kind < 9 && made.length) return one(made); if (d === 0) return next(100);
    \\      if (kind < 14) { const o = {}; made.push(o); for (let k = next(6); k > 0; k--) o[one(['a', 'b', 'c', 'dd', 'e' + next(4)])] = value(d - 1); const then = next(12); if (then === 0) Object.freeze(o); else if (then === 1) Object.seal(o); else if (then === 2) Object.preventExtensions(o); else if (then === 3) delete o.a; else if (then === 4) o.a = 0.5; return o; }
    \\      if (kind < 18) { const a = []; made.push(a); for (let k = next(6); k > 0; k--) a.push(value(d - 1)); const then = next(10); if (then === 0) a.length += next(3); else if (then === 1) delete a[0]; else if (then === 2) Object.freeze(a); return a; }
    \\      if (kind === 18) { const t = new Date(next(1e6)); made.push(t); return t; } if (kind === 19) { const b = new Blob(['x'.repeat(next(9))], { type: 'k/' + next(3) }); made.push(b); return b; }
    \\      const o = one([() => new Map([[1, value(d - 1)]]), () => new Set([value(d - 1)]), () => ({ get a() { return 1; } }), () => ({ [S]: 1, b: 2 }), () => ({ 3: 1 }), () => new Uint8Array(next(5)), () => Object.create(null), () => new (class { a = 1; })(), () => /x/, () => new File(['a'], 'n' + next(9)), () => document.createElement('p')])(); made.push(o); return o; };
    \\    const v = value(4), said = both(() => v); if (said) return `round ${round}: ${said}`; }
    \\  return 'ok'; }; 'ok'
;

test "random values have the clones that their records give" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(random_values);
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x20440);
    for (0..40) |turn| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("random values of seed {d}\n", .{seed});
        var source: [32]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "walk({d})", .{seed}));
        if (turn % 8 == 7) try fixture.collect();
    }
}
