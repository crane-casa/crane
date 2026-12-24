//! A 2D matrix is six numbers, and the JavaScript object has them (GitHub #1060; engines/v8 number_objects.zig): a DOMMatrix, a
//! DOMMatrixReadOnly.
//!
//! A page reads an element's transform by `new DOMMatrix(getComputedStyle(el).transform)`, moves it and writes it back; a drawing turns
//! the pointer's place into its own by `point.matrixTransform(matrix.inverse())`. Each matrix was an instance with sixteen numbers beside
//! its JavaScript object, and a matrix given as an argument was read by the 22 members of the dictionary DOMMatrixInit, each through the
//! getter of the page's prototype.
//!
//! What this file pins:
//! - it engages: a 2D matrix, however it is made, asks the heap for nothing, and one that is an argument is read without a call;
//! - every number is the one that a matrix with an instance gives: each member and each operation, for every kind of argument, for matrices
//!   of both kinds, with -0, NaN and infinities, in cold code and in code that V8 optimized. The oracle is an object of a subclass, which
//!   has an instance;
//! - what a page can see of an argument's reading is what it was: its own getter on the prototype, a subclass, a Proxy, a plain object, in
//!   the order that Web IDL gives;
//! - whatever asks for the platform object itself gets one, with the numbers of that moment, and it is the same object to script: a
//!   clone, another world's, one whose frame is gone.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const bind621_page = @import("bind621_page.zig");
const kept_page = @import("node650_kept_page.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;
const Page = kept_page.Page;
const expectIn = kept_page.expectIn;

fn askedOfTheHeap(fixture: *Fixture) !u64 {
    const scope = (try fixture.realm()).browserScope() orelse return error.NoBrowserScope;
    return scope.slab.stats().total_allocated;
}

const made_of_numbers = [_][]const u8{
    "if (new DOMMatrix().a === 1) k++;",
    "if (new DOMMatrixReadOnly().m44 === 1) k++;",
    "if (new DOMMatrix([1, 0, 0, 1, i, 2.5]).e === i) k++;",
    "if (new DOMMatrix(`matrix(1, 0, 0, 1, ${i}, 2.5)`).m42 === 2.5) k++;",
    "if (new DOMMatrixReadOnly('none').isIdentity) k++;",
    "{ const m = new DOMMatrix(); m.e = i; m.m42 = 0.5; if (m.m41 === i && m.f === 0.5 && m.is2D) k++; }",
    "if (shared.translate(i, 2).e === 2 * i + 5) k++;",
    "if (shared.scale(2).a === 4) k++;",
    "if (shared.scale(2, 3, 1, i, i).d === 9) k++;",
    "if (shared.rotate(0).b === 0) k++;",
    "if (shared.rotate(i).is2D) k++;",
    "if (shared.skewX(10).is2D && shared.skewY(10).is2D) k++;",
    "if (shared.flipX().a === -2) k++;",
    "if (shared.inverse().a === 0.5) k++;",
    "if (shared.multiply(other).e === 9) k++;",
    "{ const m = new DOMMatrix(); if (m.translateSelf(i, 1) === m && m.scaleSelf(2).multiplySelf(shared) === m && m.is2D) k++; }",
    "if (new DOMPoint(i, 1).matrixTransform(shared).x === 2 * i + 5) k++;",
    "if (shared.transformPoint(new DOMPoint(i, 1)).x === 2 * i + 5) k++;",
    "if (DOMMatrix.fromMatrix(shared).e === 5) k++;",
    "if (quad.getBounds().width === 3) k++;",
};

test "node650: a 2D matrix asks the heap for nothing, however it is made, and an argument that is one is read where it is" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\for (let i = 0; i < 2; i++) { new DOMMatrix(); new DOMMatrixReadOnly(); new DOMPoint(); new DOMRect(); }
        \\globalThis.shared = new DOMMatrix([2, 0, 0, 3, 5, 7]); globalThis.other = new DOMMatrix([1, 0, 0, 1, 2, 2]); globalThis.quad = new DOMQuad({}, { x: 3 }, { x: 3, y: 4 }, { y: 4 }); quad.p1; 'ok'
    );
    inline for (made_of_numbers) |body| {
        const asked = try askedOfTheHeap(&fixture);
        const bound = try fixture.counter("number_objects_bound");
        try fixture.expectOk(comptime loopOf(body));
        const blocks = try askedOfTheHeap(&fixture) - asked;
        // One of the hundred may find something owed at a binding's return, which the generic callback pays.
        errdefer std.debug.print("{s}: {d} blocks for a hundred, {d} matrices that got an instance\n", .{ body, blocks, (fixture.counter("number_objects_bound") catch 0) - bound });
        try testing.expect(blocks <= 10);
        try testing.expect(try fixture.counter("number_objects_bound") - bound <= 5);
    }
}

const same_script =
    \\const T = { DOMMatrix, DOMMatrixReadOnly };
    \\for (const Type of Object.values(T)) { new Type(); new Type(); }
    \\const members = ['a', 'b', 'c', 'd', 'e', 'f', 'm11', 'm12', 'm13', 'm14', 'm21', 'm22', 'm23', 'm24', 'm31', 'm32', 'm33', 'm34', 'm41', 'm42', 'm43', 'm44', 'is2D', 'isIdentity'];
    \\const show = (v) => typeof v === 'number' ? (Object.is(v, -0) ? '-0' : String(v)) : v && typeof v === 'object' ? (v instanceof DOMMatrixReadOnly ? all(v) : JSON.stringify(v)) : String(v);
    \\const all = (o) => Object.getPrototypeOf(o)[Symbol.toStringTag] + '[' + members.map((m) => show(o[m])).join() + ']';
    \\const told = (step) => { try { return show(step()); } catch (e) { return e.constructor.name + ' ' + e.name; } };
    \\const values = [0, 1, -1, 2147483647, 1073741824, -1073741825, 0.5, -0, NaN, Infinity, -Infinity, 1e308, 5e-324, 9007199254740993, undefined, null, true, '5', ' 1.5 ', '', 'x', [], [7], {}, { valueOf() { return 3; } }, { valueOf() { throw new RangeError('mine'); } }, Symbol.iterator, 10n];
    \\const pair = (name, ...given) => [() => new T[name](...given), () => new (class extends T[name] {})(...given)];
    \\const named = (v) => typeof v === 'symbol' ? 'symbol' : typeof v === 'object' && v ? Object.prototype.toString.call(v) : typeof v + ' ' + show(v);
    \\const inits = [[], ['none'], [''], ['matrix(1, 2, 3, 4, 5, 6)'], ['matrix(1,2,3,4,5,6)'], [' matrix( 1 , -2.5 , 3e2 , .5 , +6 , -0 ) '], ['MATRIX(1, 0, 0, 1, 0, 0)'], ['matrix(1, 2, 3, 4, 5)'], ['matrix(1, 2, 3, 4, 5, 6, 7)'], ['matrix(1, 2, 3, 4, 5px, 6)'], ['matrix(1 2 3 4 5 6)'], ['matrix(1, 0, 0, 1, 1e400, 0)'], ['matrix(1, 0, 0, 1, 0, 0) scale(2)'], ['matrix(1, 0, 0, 1, calc(1 + 1), 0)'], ['matrix(1, 0, 0, 1, 0, 0'], ['matrix(1, 0, 0, 1, 0, 0)x'], ['matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)'], ['matrix(00.10, 1., 0, 1, 0, 0)'], ['matrix(1e-3, 0, 0, 1E3, 0, 0)'], ['rotate(45deg)'], ['translate(10px, 20px)'], ['translate(10%)'], ['initial'], ['x'],
    \\  [[1, 2, 3, 4, 5, 6]], [[1.5, -0, NaN, Infinity, -Infinity, 1e-300]], [[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]], [[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]], [[1, 2, 3, 4, 5]], [[]], [['1', '2', '3', '4', '5', '6']], [[1, , 3, 4, 5, 6]], [new Set([1, 2, 3, 4, 5, 6])], [new Float64Array([1, 2, 3, 4, 5, 6])], [{ *[Symbol.iterator]() { yield* [1, 2, 3, 4, 5, 6]; } }], [undefined], [null], [7], [{}], [[1, 2, 3, 4, 5, 6], 'more'], [new DOMMatrix([1, 2, 3, 4, 5, 6])], [[1, 2, 3, 4, 5, Symbol.iterator]]];
    \\'ok'
;

test "node650: a matrix that is numbers gives the numbers that one with an instance does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(same_script);
    // Every way to make one.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  for (const name of Object.keys(T)) for (const given of inits) { const [mine, theirs] = pair(name, ...given).map(told); if (mine !== theirs) bad.push(name + '(' + given.map(named) + ' ' + String(typeof given[0] === 'symbol' ? 'symbol' : typeof given[0] === 'object' ? '' : given[0]) + '): ' + mine + ' for ' + theirs); }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // Every value written to each of its elements, one after another and beside others.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  for (const member of members) for (const v of values) for (const init of [[], [[1, 2, 3, 4, 5, 6]], ['matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)']]) {
        \\    const [mine, theirs] = pair('DOMMatrix', ...init).map((make) => { const o = make(), said = told(() => { o[member] = v; return 'written'; }); o.b = 0.25; o.m22 = 8; return said + ' ' + all(o); });
        \\    if (mine !== theirs) bad.push(init + '.' + member + ' = ' + named(v) + ': ' + mine + ' for ' + theirs);
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // Every operation, with each value in each place, of matrices of both kinds.
    try fixture.expectOk(
        \\globalThis.operations = { translate: 3, scale: 6, scaleNonUniform: 2, scale3d: 4, rotate: 3, rotateFromVector: 2, rotateAxisAngle: 4, skewX: 1, skewY: 1, flipX: 0, flipY: 0, inverse: 0,
        \\  translateSelf: 3, scaleSelf: 6, scale3dSelf: 4, rotateSelf: 3, rotateFromVectorSelf: 2, rotateAxisAngleSelf: 4, skewXSelf: 1, skewYSelf: 1, invertSelf: 0, toFloat32Array: 0, toFloat64Array: 0, toString: 0, toJSON: 0 };
        \\globalThis.receivers = [[], [[2, 0, 0, 3, 5, 7]], [[1, 2, 3, 4, 5, 6]], [[1, 2, 2, 4, 5, 6]], [[-0, 0, 0, -0, -0, 0]], [[NaN, 1, Infinity, 2, 3, 4]], [[1e200, 1e200, 1e200, -1e200, 1, 1]], ['matrix3d(1, 2, 0, 0, 0, 1, 0, 0, 0, 0, 1, 3, 4, 0, 0, 1)']];
        \\(() => {
        \\  const bad = [];
        \\  for (const [operation, count] of Object.entries(operations)) for (const init of receivers) for (const name of operation.endsWith('Self') ? ['DOMMatrix'] : Object.keys(T)) {
        \\    const lists = [[]]; for (let at = 0; at < count; at++) for (const v of values) { const given = [2, 0.5, -1, 3, 0.25, 7].slice(0, count); given[at] = v; lists.push(given, given.slice(0, at + 1)); }
        \\    for (const given of lists) {
        \\      const [mine, theirs] = pair(name, ...init).map((make) => { const o = make(); let made; const said = told(() => made = o[operation](...given)); return said + (made === o ? ' itself' : '') + ' then ' + all(o); });
        \\      const without = (s) => s.replace(/^(DOMMatrix(?:ReadOnly)?)/, '$1');
        \\      if (without(mine) !== without(theirs)) bad.push(name + '(' + init + ').' + operation + '(' + given.map(named) + '): ' + mine + ' for ' + theirs);
        \\    }
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // In code that V8 optimizes.
    try fixture.expectOk(
        \\(() => {
        \\  const sum = (m) => m.a + m.b + m.c + m.d + m.e + m.f + m.m11 + m.m33 + m.m43 + (m.is2D ? 100 : 0) + (m.isIdentity ? 1000 : 0);
        \\  const [mine, theirs] = pair('DOMMatrix', [1, 2, 3, 4, 5, 6.5]).map((make) => make()), want = sum(theirs);
        \\  for (let i = 0; i < 60000; i++) if (sum(mine) !== want) return 'read: ' + sum(mine) + ' for ' + want + ' at ' + i;
        \\  let m = new DOMMatrix(), total = 0; for (let i = 0; i < 30000; i++) { m = m.translate(1, 0.5); m.a = 1; total += m.multiply(new DOMMatrix([1, 0, 0, 1, 1, 1])).e; }
        \\  return m.e === 30000 && m.f === 15000 && total === 450045000 ? 'ok' : [m.e, m.f, total].join();
        \\})()
    );
}

test "node650: a matrix that is an argument is read as the dictionary it stands for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(same_script);
    try fixture.expectOk(
        \\globalThis.uses = [(m) => new DOMMatrix([2, 1, 0, 3, 5, 7]).multiply(m), (m) => new DOMMatrix([2, 1, 0, 3, 5, 7]).multiplySelf(m), (m) => new DOMMatrix([2, 1, 0, 3, 5, 7]).preMultiplySelf(m), (m) => DOMMatrix.fromMatrix(m), (m) => DOMMatrixReadOnly.fromMatrix(m),
        \\  (m) => new DOMPoint(1, -2, 0.5, 3).matrixTransform(m), (m) => new DOMPointReadOnly(4).matrixTransform(m), (m) => new DOMMatrixReadOnly().multiply(m), (m) => new DOMMatrix('matrix3d(1, 2, 0, 0, 0, 1, 0, 0, 0, 0, 1, 3, 4, 0, 0, 1)').multiply(m)];
        \\globalThis.receivers = [[], [[2, 0, 0, 3, 5, 7]], [[1.5, -0, NaN, Infinity, -5, 6]], ['matrix3d(1, 2, 0, 0, 0, 1, 0, 0, 0, 0, 1, 3, 4, 0, 0, 1)']];
        \\(() => {
        \\  const bad = [];
        \\  for (const use of uses) {
        \\    for (const name of Object.keys(T)) for (const init of receivers) {
        \\      const [mine, theirs] = pair(name, ...init).map((make) => told(() => use(make())));
        \\      if (mine !== theirs) bad.push(use + ' of ' + name + '(' + init + '): ' + mine + ' for ' + theirs);
        \\      // One that has been written, and one that has become an instance.
        \\      const [written, theirs2] = pair('DOMMatrix', ...init).map((make) => told(() => { const m = make(); m.m13 = -0; m.f = 9; return use(m); }));
        \\      if (written !== theirs2) bad.push(use + ' of one that was written: ' + written + ' for ' + theirs2);
        \\    }
        \\    for (const plain of [undefined, null, {}, { a: 2 }, { a: 2, m11: 3 }, { a: 2, m11: 2, is2D: true }, { m13: 1 }, { m13: 1, is2D: true }, 7, 'x', [], new DOMPoint(1, 2), { get e() { return 4; } }]) {
        \\      const said = told(() => use(plain)), asInit = told(() => use(plain === null || plain === undefined ? undefined : typeof plain === 'object' ? Object.create(plain) : plain));
        \\      if (said !== asInit) bad.push(use + ' of ' + named(plain) + ': ' + said + ' for ' + asInit);
        \\    }
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // A page's own getter, and everything else that a page can see of the reading.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], check = (what, got, want) => { if (String(got) !== String(want)) bad.push(what + ': ' + got + ' for ' + want); };
        \\  const order = ['a', 'b', 'c', 'd', 'e', 'f', 'm11', 'm12', 'm21', 'm22', 'm41', 'm42', 'is2D', 'm13', 'm14', 'm23', 'm24', 'm31', 'm32', 'm33', 'm34', 'm43', 'm44'];
        \\  const shared = new DOMMatrix([1, 0, 0, 1, 10, 20]), point = new DOMPoint(1, 1), seen = [];
        \\  // A Proxy is a plain object to it: read member by member.
        \\  const proxy = new Proxy(shared, { get(target, key) { seen.push(key); return Reflect.get(target, key, target); } });
        \\  check('through a Proxy', point.matrixTransform(proxy).x, 11); check('the order', seen.join(), order.filter((m) => seen.includes(m)).length === order.length ? seen.join() : order.join());
        \\  const seenOfPlain = []; point.matrixTransform(new Proxy({ e: 3 }, { get(target, key) { seenOfPlain.push(key); return target[key]; } })); check('the same as of a plain object', seen.join(), seenOfPlain.join());
        \\  // An own property of the matrix is what its getter would have been.
        \\  const own = new DOMMatrix([1, 0, 0, 1, 10, 20]); Object.defineProperty(own, 'e', { value: 100 }); Object.defineProperty(own, 'm41', { value: 100 }); check('an own property', point.matrixTransform(own).x, 101); check('the one beside it', point.matrixTransform(shared).x, 11);
        \\  // A subclass with a getter of its own.
        \\  class Own extends DOMMatrix { get e() { return 50; } get m41() { return 50; } } check('a subclass', point.matrixTransform(new Own()).x, 51);
        \\  // The prototype's, replaced and put back; and one between the two.
        \\  const proto = DOMMatrixReadOnly.prototype, was = { e: Object.getOwnPropertyDescriptor(proto, 'e'), m41: Object.getOwnPropertyDescriptor(proto, 'm41') }, mutable = { e: Object.getOwnPropertyDescriptor(DOMMatrix.prototype, 'e'), m41: Object.getOwnPropertyDescriptor(DOMMatrix.prototype, 'm41') };
        \\  for (let round = 0; round < 3; round++) {
        \\    for (const [of, kept, make] of [[proto, was, () => new DOMMatrixReadOnly([1, 0, 0, 1, 10, 20])], [DOMMatrix.prototype, mutable, () => new DOMMatrix([1, 0, 0, 1, 10, 20])]]) {
        \\      const before = make(); check('before', point.matrixTransform(before).x, 11);
        \\      for (const m of ['e', 'm41']) Object.defineProperty(of, m, { get() { return 70; }, configurable: true });
        \\      check('a getter replaced, of one made before', point.matrixTransform(before).x, 71); check('and of one made after', point.matrixTransform(make()).x, 71); check('multiply', new DOMMatrix().multiply(before).e, 70);
        \\      for (const m of ['e', 'm41']) Object.defineProperty(of, m, kept[m]); check('put back', point.matrixTransform(before).x, 11);
        \\    }
        \\    // One between the two, where the prototype object takes another prototype: it takes none today.
        \\    const saved = Object.getPrototypeOf(DOMMatrix.prototype), between = Object.create(saved, { is2D: { get() { throw new RangeError('mine'); } } });
        \\    if (Reflect.setPrototypeOf(DOMMatrix.prototype, between)) { check('a prototype put between', told(() => point.matrixTransform(shared)), 'RangeError RangeError'); Reflect.setPrototypeOf(DOMMatrix.prototype, saved); check('and taken out', point.matrixTransform(shared).x, 11); }
        \\  }
        \\  // Another prototype, or none.
        \\  const bare = new DOMMatrix([1, 0, 0, 1, 10, 20]); Object.setPrototypeOf(bare, null); check('no prototype', point.matrixTransform(bare).x, 1); Object.setPrototypeOf(bare, { e: 5 }); check('another', point.matrixTransform(bare).x, 6);
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
}

test "node650: a matrix of numbers is a platform object wherever one is asked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(same_script);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  const uses = [
        \\    (o) => JSON.stringify(o), (o) => Object.keys(o.toJSON()).join(), (o) => `${o}`, (o) => Object.prototype.toString.call(o), (o) => Reflect.ownKeys(o).length, (o, Type) => o instanceof Type,
        \\    (o) => { const c = structuredClone(o); return [c !== o, all(c)].join(); }, (o) => { const c = structuredClone({ a: o, b: o }); return c.a === c.b; },
        \\    (o) => new CustomEvent('x', { detail: o }).detail === o, (o) => { o.mine = 1; return o.mine + JSON.stringify(o) + o.mine; }, (o) => { const map = new WeakMap([[o, 1]]); o.toJSON(); return map.get(o); }, (o) => { Object.freeze(o); return all(o) + told(() => { 'use strict'; o.a = 5; }) + o.a; },
        \\    (o) => DOMRectReadOnly.prototype.toJSON.call(o), (o) => EventTarget.prototype.addEventListener.call(o, 'x', null), (o) => { const get = Object.getOwnPropertyDescriptor(DOMRectReadOnly.prototype, 'x').get; return get.call(o); },
        \\    (o) => { o.setMatrixValue && o.setMatrixValue('matrix(1, 2, 3, 4, 5, 6)'); return all(o); }, (o) => { o.setMatrixValue && o.setMatrixValue('translateZ(4px)'); return all(o); },
        \\  ];
        \\  for (const name of Object.keys(T)) for (const init of [[], [[1, 2, 3, 4, 5, 6]], [[0.5, -0, NaN, Infinity, 1, 2]], ['translateZ(3px)']]) for (const use of uses) {
        \\    const [mine, theirs] = pair(name, ...init).map((make) => { const o = make(), said = told(() => use(o, T[name])); return said + ' then ' + all(o); });
        \\    if (mine !== theirs) bad.push(name + '(' + init + ') ' + use + ': ' + mine + ' for ' + theirs);
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // They live and die as any object does.
    try fixture.expectOk(
        \\globalThis.kept = []; globalThis.whole = () => kept.filter(([o, i]) => o.a !== 1 || o.e !== i + 0.5 || o.m42 !== -i || o.is2D !== (i % 5 !== 0)).length;
        \\for (let i = 0; i < 6000; i++) { const o = new DOMMatrix([1, 0, 0, 1, i + 0.5, -i]); if (i % 5 === 0) o.m33 = 2; if (i % 3 === 0) kept.push([o, i]); if (i % 21 === 0) structuredClone(o); } whole() === 0 ? 'ok' : whole() + ' are wrong'
    );
    try fixture.collect();
    try fixture.expectOk("whole() === 0 ? 'ok' : whole() + ' are wrong'");
}

test "node650: a frame's matrices are the frame's, and are read after its end" {
    const page = try Page.open(kept_page.markup);
    defer page.close();
    try page.run(
        \\const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow; for (let i = 0; i < 2; i++) { new W.DOMMatrix(); new DOMMatrix(); new DOMPoint(); }
        \\const theirs = new W.DOMMatrix([1, 0, 0, 1, 2.5, 3]), read = (m) => [m.a, m.e, m.m42, m.is2D].join(), tries = (step) => { try { return String(step()); } catch (e) { return e.name; } };
    );
    try page.expectText("[Object.getPrototypeOf(theirs) === W.DOMMatrix.prototype, read(theirs), Object.getPrototypeOf(theirs.translate(1)) === W.DOMMatrix.prototype, new DOMMatrix().multiply(theirs).e, Object.getPrototypeOf(DOMMatrix.prototype.translate.call(theirs, 1)) === W.DOMMatrix.prototype].join()", "true,1,2.5,3,true,true,2.5,true");
    try page.run("frame.remove();");
    try page.collect();
    try page.expectText("[read(theirs), new DOMMatrix().multiply(theirs).e, new DOMPoint(1).matrixTransform(theirs).x].join()", "1,2.5,3,true,2.5,3.5");
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(kept_page.markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_matrices__", false);
    try expectIn(world, "for (let i = 0; i < 3; i++) new DOMMatrix(); [new DOMMatrix([1, 0, 0, 1, 3, 4]).e, new DOMMatrix().translate(2).e].join()", "3,2");
    try expectIn(world, "globalThis.got = []; document.addEventListener('hand', (e) => { got.push(e.detail); }); 'ok'", "ok");
    try page.run("new DOMMatrix(); globalThis.handed = new DOMMatrix([1, 0, 0, 1, 2.5, 3]); handed.mine = 'page'; document.dispatchEvent(new CustomEvent('hand', { detail: handed }));");
    try expectIn(world, "const m = got[0]; [Object.getPrototypeOf(m) === DOMMatrix.prototype, m.mine === undefined, m.e, (m.f = 10, m.m42)].join()", "true,true,2.5,10");
    try page.expectText("[handed.f, handed.mine, (handed.a = 7, handed.m11)].join()", "10,page,7");
    try expectIn(world, "m.a", "7");
}

test "node650: a page's matrix is one platform object to an isolated world and to the page" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}
