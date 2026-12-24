//! An object whose state is a few numbers has them in the JavaScript object, and nothing beside it (GitHub #1041; engines/v8
//! number_objects.zig): a DOMRect, a DOMRectReadOnly, a DOMPoint, a DOMPointReadOnly.
//!
//! A page that measures makes one after another, reads two or three numbers of each and drops it; each had an instance, a state, a
//! wrapper's record and an end of its own.
//!
//! What this file pins:
//! - it engages: such an object asks the heap for nothing, from the realm's second on, and is read and written so;
//! - every number is the one an object with an instance gives. The oracle is an object of a subclass, which has one: each member, for
//!   every kind of argument, in cold code and in code that V8 optimized;
//! - whatever asks for the platform object itself gets one, with the numbers of that moment, and it is the same object to script;
//! - each realm's are its own: a frame's, a removed frame's, an isolated world's.
//!
//! The debugger's side: tests/v8/node650_prepared_object_test.zig.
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
    "if (new DOMRect(1, 2, 3, i).height === i) k++;",
    "if (new DOMRectReadOnly(i).x === i) k++;",
    "if (new DOMPoint(-i, 0.5).y === 0.5) k++;",
    "if (new DOMPointReadOnly(1, 2, 3).w === 1) k++;",
    "if (new DOMRect().width === 0) k++;",
    "if (new DOMRect(undefined, i, undefined).top === i) k++;",
    "{ const r = new DOMRect(i, 1.25, -10, 20); if (r.left === i - 10 && r.right === i && r.top === 1.25 && r.bottom === 21.25) k++; }",
    "{ const r = new DOMRect(1, 2, 3, 4); r.x = i; r.width = 0.5; if (r.right === i + 0.5) k++; }",
    "{ const p = new DOMPoint(); p.x = p.y = i; p.z = -0; p.w = NaN; if (p.x + p.y === 2 * i && Object.is(p.z, -0) && p.w !== p.w) k++; }",
};

test "node650: an object of a few numbers asks the heap for nothing, and is read and written where it is" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new DOMRect(); new DOMRectReadOnly(); new DOMPoint(); new DOMPointReadOnly(); 'ok'");
    inline for (made_of_numbers) |body| {
        const asked = try askedOfTheHeap(&fixture);
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const blocks = try askedOfTheHeap(&fixture) - asked;
        // One of the hundred may find something owed at a binding's return, which the generic callback pays.
        errdefer std.debug.print("{s}: {d} blocks for a hundred\n", .{ body, blocks });
        try testing.expect(blocks <= 10);
        try testing.expect(try fixture.bindingEntries() - entries <= 5);
    }
}

test "node650: a rectangle that an element is asked for is numbers too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // One that has a box, where the platform gives any, and one that has none; the realm's first of the interface is the generic callback's.
    try fixture.expectOk(
        \\globalThis.el = document.body.appendChild(document.createElement('div')); el.style.cssText = 'position: absolute; left: 3px; top: 4.5px; width: 50px; height: 6px'; globalThis.off = document.createElement('p');
        \\new DOMRect(); el.getBoundingClientRect(); globalThis.want = JSON.stringify(el.getBoundingClientRect()); globalThis.right = JSON.parse(want).right; 'ok'
    );
    const bound = try fixture.counter("number_objects_bound");
    inline for (.{
        "if (off.getBoundingClientRect().width === 0) k++;",
        "if (el.getBoundingClientRect().right === right) k++;",
        "{ const r = el.getBoundingClientRect(); r.x = i; r.width = 0.5; if (r.right === i + 0.5) k++; }",
    }) |body| {
        const asked = try askedOfTheHeap(&fixture);
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const blocks = try askedOfTheHeap(&fixture) - asked;
        errdefer std.debug.print("{s}: {d} blocks for a hundred\n", .{ body, blocks });
        try testing.expect(blocks <= 10);
        try testing.expect(try fixture.bindingEntries() - entries <= 5);
    }
    try testing.expectEqual(bound, try fixture.counter("number_objects_bound"));
    // Each call's is its own, of the element's realm, and a platform object to whoever asks for one.
    try fixture.expectOk(
        \\(() => {
        \\  const a = el.getBoundingClientRect(), b = el.getBoundingClientRect(); a.mine = 1; a.y = -1;
        \\  const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow, theirs = W.document.createElement('p'); W.document.body.append(theirs); theirs.getBoundingClientRect();
        \\  const said = [a !== b, 'mine' in b, JSON.stringify(b) === want, JSON.stringify(structuredClone(b)) === want, JSON.stringify(DOMRect.fromRect(b)) === want, Object.getPrototypeOf(b) === DOMRect.prototype,
        \\    Object.getPrototypeOf(theirs.getBoundingClientRect()) === W.DOMRect.prototype, Object.getPrototypeOf(Element.prototype.getBoundingClientRect.call(theirs)) === W.DOMRect.prototype].join();
        \\  frame.remove();
        \\  return said === 'true,false,true,true,true,true,true,true' ? 'ok' : said;
        \\})()
    );
}

const same_script =
    \\const T = { DOMRect, DOMRectReadOnly, DOMPoint, DOMPointReadOnly };
    \\for (const Type of Object.values(T)) { new Type(); new Type(); }
    \\const told = (step) => { try { const v = step(); return typeof v === 'number' ? (Object.is(v, -0) ? '-0' : String(v)) : typeof v === 'object' && v ? JSON.stringify(v) : String(v); } catch (e) { return e.constructor.name + ' ' + e.name; } };
    \\const members = { DOMRect: ['x', 'y', 'width', 'height', 'top', 'right', 'bottom', 'left'], DOMPoint: ['x', 'y', 'z', 'w'] };
    \\members.DOMRectReadOnly = members.DOMRect; members.DOMPointReadOnly = members.DOMPoint;
    \\const all = (name, o) => members[name].map((m) => m + '=' + told(() => o[m])).join();
    \\const values = [0, 1, -1, 2147483647, 1073741823, 1073741824, -1073741824, -1073741825, 4294967296, 0.5, -0, NaN, Infinity, -Infinity, 1e308, -1e308, 5e-324, 9007199254740993, undefined, null, true, false, '5', ' 1.5 ', '', 'x', [], [7], {}, { valueOf() { return 3; } }, { valueOf() { throw new RangeError('mine'); } }, Symbol.iterator, 10n];
    \\const pair = (Type, ...given) => [() => new Type(...given), () => new (class extends Type {})(...given)];
    \\'ok'
;

test "node650: an object of a few numbers gives the numbers that one with an instance does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(same_script);
    // Every value in every place, and beside a neighbour of each kind.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  const check = (name, given) => {
        \\    const [mine, theirs] = pair(T[name], ...given), got = told(() => all(name, mine())), want = told(() => all(name, theirs()));
        \\    if (got !== want) bad.push(name + '(' + given.map((v) => typeof v === 'symbol' ? 'symbol' : typeof v === 'object' && v ? 'object' : String(v)).join() + '): ' + got + ' for ' + want);
        \\  };
        \\  for (const name of Object.keys(T)) for (const v of values) {
        \\    for (let at = 0; at < 4; at++) { const given = [3, -4, 0.25, 8]; given[at] = v; check(name, given); check(name, given.slice(0, at + 1)); }
        \\    check(name, [v, v, v, v]); check(name, [v, v, v, v, v]);
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // Every value written to each number that can be, and what a wrong receiver comes to.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  for (const [name, places] of [['DOMRect', ['x', 'y', 'width', 'height']], ['DOMPoint', ['x', 'y', 'z', 'w']]]) for (const place of places) for (const v of values) {
        \\    const [mine, theirs] = pair(T[name], 1, 2.5, -3, 4).map((make) => { const o = make(); const said = told(() => { o[place] = v; return 'written'; }); return said + ' ' + all(name, o); });
        \\    if (mine !== theirs) bad.push(name + '.' + place + ' = ' + (typeof v === 'symbol' ? 'symbol' : typeof v) + ': ' + mine + ' for ' + theirs);
        \\  }
        \\  const get = (I, m) => Object.getOwnPropertyDescriptor(T[I].prototype, m).get, set = (I, m) => Object.getOwnPropertyDescriptor(T[I].prototype, m).set;
        \\  const refused = (what, step) => { const said = told(step); if (said !== 'TypeError TypeError') bad.push(what + ': ' + said); };
        \\  const objects = [new DOMRect(1, 2, 3, 4), new DOMRectReadOnly(1, 2, 3, 4), new DOMPoint(1, 2, 3, 4), new DOMPointReadOnly(1, 2, 3, 4), new DOMMatrix(), document, {}, Object.create(new DOMRect(5))];
        \\  objects.forEach((o, i) => {
        \\    if (i > 1) for (const m of ['x', 'right']) refused('a rect read of ' + i, () => get('DOMRectReadOnly', m).call(o));
        \\    if (i !== 2 && i !== 3) refused('a point read of ' + i, () => get('DOMPointReadOnly', 'w').call(o));
        \\    if (i !== 0) refused('a rect write of ' + i, () => set('DOMRect', 'x').call(o, 9));
        \\    if (i !== 2) refused('a point write of ' + i, () => set('DOMPoint', 'x').call(o, 9));
        \\  });
        \\  if (objects.slice(0, 4).map((o) => o.x).join() !== '1,1,1,1') bad.push('one of them was written');
        \\  // A read-only one is not written, in either mode.
        \\  const still = new DOMRectReadOnly(1); still.x = 5; if (still.x !== 1) bad.push('a read-only one was written');
        \\  if (told(() => { 'use strict'; still.x = 5; }) !== 'TypeError TypeError') bad.push('a read-only one was written in strict code');
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
    // In code that V8 optimizes, whose reads are calls of another kind: integers, and what is none.
    try fixture.expectOk(
        \\(() => {
        \\  const sum = (r) => r.x + r.y + r.width + r.height + r.top + r.right + r.bottom + r.left, reads = (p) => p.x + p.y * p.z - p.w;
        \\  const integers = [new DOMRect(1, 2, 3, 4), new DOMRectReadOnly(1, 2, 3, 4), new (class extends DOMRect {})(1, 2, 3, 4)], others = [new DOMRect(1.5, -2, -3, 4.25), new (class extends DOMRect {})(1.5, -2, -3, 4.25)];
        \\  for (const o of integers) for (let i = 0; i < 60000; i++) if (sum(o) !== 23) return 'integers: ' + sum(o) + ' at ' + i;
        \\  for (const o of others) for (let i = 0; i < 60000; i++) if (sum(o) !== 1) return 'others: ' + sum(o) + ' at ' + i;
        \\  let total = 0; for (let i = 0; i < 60000; i++) { const p = new DOMPoint(i, 2, 0.5); p.z += 0.5; total += reads(p) - i; }
        \\  return total === 60000 ? 'ok' : 'points: ' + total;
        \\})()
    );
}

test "node650: an object of numbers is a platform object wherever one is asked for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(same_script);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  const uses = [
        \\    (o) => JSON.stringify(o), (o) => o.toJSON(), (o) => Object.prototype.toString.call(o), (o) => Reflect.ownKeys(o).length, (o) => ({ ...o }), (o, Type) => o instanceof Type,
        \\    (o, Type) => { const c = structuredClone(o); return [c !== o, Object.getPrototypeOf(c) === Type.prototype || Object.getPrototypeOf(o) !== Type.prototype, JSON.stringify(c)].join(); },
        \\    (o) => JSON.stringify(structuredClone({ a: [o, o] })), (o) => { const c = structuredClone({ a: o, b: o }); return c.a === c.b; },
        \\    (o) => new CustomEvent('x', { detail: o }).detail === o, (o) => { o.mine = 1; return o.mine + JSON.stringify(o) + o.mine; }, (o) => document.body.appendChild(o), (o) => { const map = new WeakMap([[o, 1]]); o.toJSON(); return map.get(o); },
        \\    (o) => { Object.freeze(o); o.x; return JSON.stringify(o); }, (o) => EventTarget.prototype.addEventListener.call(o, 'x', null),
        \\  ];
        \\  const own = {
        \\    DOMRect: [(o) => DOMRect.fromRect(o), (o) => DOMRectReadOnly.fromRect(o), (o) => { o.toJSON(); o.x = 9; return o; }, (o) => { o.x = 9; o.toJSON(); o.y = 0.5; return [o.right, JSON.stringify(o)].join(); }, (o) => DOMQuad.fromRect(o).p3],
        \\    DOMPoint: [(o) => DOMPoint.fromPoint(o), (o) => o.matrixTransform(new DOMMatrix([2, 0, 0, 2, 1, 1])), (o) => new DOMQuad(o).p1, (o) => { o.matrixTransform(); o.w = -0; return Object.is(o.w, -0) + JSON.stringify(o); }, (o) => new DOMMatrix([1, 0, 0, 1, 5, 6]).transformPoint(o)],
        \\  };
        \\  own.DOMRectReadOnly = [own.DOMRect[0], own.DOMRect[4]]; own.DOMPointReadOnly = own.DOMPoint.slice(0, 3);
        \\  for (const name of Object.keys(T)) for (const given of [[1, 2, 3, 4], [0.5, -0, NaN, Infinity], []]) for (const use of [...uses, ...own[name]]) {
        \\    const [mine, theirs] = pair(T[name], ...given).map((make) => { const o = make(), said = told(() => use(o, T[name])); return said + ' then ' + all(name, o); });
        \\    if (mine !== theirs) bad.push(name + '(' + given + ') ' + use + ': ' + mine + ' for ' + theirs);
        \\  }
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
}

test "node650: the JSON of an object of numbers is made at once, of the numbers that are its own" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new DOMRect(); new DOMPoint(); new DOMRectReadOnly(); new DOMPointReadOnly(); globalThis.instance = new (class extends DOMRect {})(1, 2.5, -3, 4); 'ok'");
    // With no instance made for it, and of one that has an instance with no handle for each of its eight members.
    const bound = try fixture.counter("number_objects_bound");
    inline for (.{ "if (JSON.stringify(new DOMRect(i, 2, 3, 4)) === `{\"x\":${i},\"y\":2,\"width\":3,\"height\":4,\"top\":2,\"right\":${i + 3},\"bottom\":6,\"left\":${i}}`) k++;", "if (Object.values(new DOMPoint(i, 0.5).toJSON()).join() === i + ',0.5,0,1') k++;", "if (instance.toJSON().left === -2) k++;" }) |body| {
        const handles = try fixture.counter("globals_created");
        try fixture.expectOk(comptime loopOf(body));
        const made = try fixture.counter("globals_created") - handles;
        errdefer std.debug.print("{s}: {d} handles for a hundred\n", .{ body, made });
        try testing.expect(made < 500);
    }
    try testing.expectEqual(bound, try fixture.counter("number_objects_bound"));
    // The object is an ordinary one, of the realm whose function it is, with its keys in the attributes' order; and toJSON() asks its receiver.
    try fixture.expectOk(
        \\(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow, there = W.DOMRectReadOnly.prototype.toJSON.call(new DOMRect(1, -0, NaN, Infinity)), here = new DOMRect(1).toJSON();
        \\  const descriptors = Object.values(Object.getOwnPropertyDescriptors(here)).every((d) => d.writable && d.enumerable && d.configurable && typeof d.value === 'number');
        \\  here.x = 'mine'; here.more = 1; const next = new DOMRect(1).toJSON();
        \\  const refused = [{}, document, new DOMPoint(1), new DOMMatrix(), DOMRect.prototype].map((o) => { try { DOMRectReadOnly.prototype.toJSON.call(o); return 'took it'; } catch (e) { return e.constructor.name; } }).join();
        \\  const said = [Object.getPrototypeOf(there) === W.Object.prototype, Object.getPrototypeOf(here) === Object.prototype, Object.keys(there).join(), descriptors, next.x, 'more' in next, Object.is(there.y, -0), there.width !== there.width, there.right !== there.right, there.bottom, refused].join(' ');
        \\  frame.remove();
        \\  return said === 'true true x,y,width,height,top,right,bottom,left true 1 false true true true Infinity TypeError,TypeError,TypeError,TypeError,TypeError' ? 'ok' : said;
        \\})()
    );
}

test "node650: objects of numbers live and die as any object does, and keep their numbers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\new DOMRect(); new DOMPoint(); globalThis.kept = []; globalThis.dropped = [];
        \\for (let i = 0; i < 9000; i++) {
        \\  const o = i % 2 ? new DOMRect(i, i + 0.5, -i, 1) : new DOMPoint(i, i + 0.5, -i);
        \\  if (i % 3 === 0) { if (i % 9 === 0) o.toJSON(); kept.push([o, i]); } else if (i % 3 === 1) dropped.push(new WeakRef(o));
        \\}
        \\globalThis.whole = () => kept.filter(([o, i]) => i % 2 ? o.x !== i || o.y !== i + 0.5 || o.left !== 0 || o.right !== i || o.height !== 1 : o.x !== i || o.y !== i + 0.5 || !Object.is(o.z, -i) || o.w !== 1).length;
        \\whole() === 0 ? 'ok' : whole() + ' are wrong'
    );
    try fixture.collect();
    try fixture.expectOk("whole() === 0 && dropped.filter((ref) => ref.deref()).length < 60 ? 'ok' : whole() + ' are wrong, ' + dropped.filter((ref) => ref.deref()).length + ' are left'");
    try fixture.expectOk("kept.every(([o, i]) => JSON.parse(JSON.stringify(o)).x === i) && whole() === 0 ? 'ok' : 'wrong'");
    try fixture.collect();
    try fixture.expectOk("const wrong = whole(); kept = dropped = null; wrong === 0 && new DOMRect(1.5, 2).x === 1.5 ? 'ok' : wrong + ' are wrong'");
    try fixture.collect();
}

test "node650: a frame's objects of numbers are the frame's, and are read after its end" {
    const page = try Page.open(kept_page.markup);
    defer page.close();
    try page.run(
        \\const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow;
        \\const theirs = ['DOMRect', 'DOMPoint'].map((name) => { const Type = W[name]; new Type(); new Type(); return [new Type(1, 2.5, 3), new (W.eval('(class extends ' + name + ' {})'))(1, 2.5, 3)]; });
        \\const read = (o) => ['x', 'y', 'width', 'right', 'z', 'w'].map((m) => o[m]).join(), tries = (step) => { try { return String(step()); } catch (e) { return e.name; } };
        \\const steps = [read, (o) => DOMRectReadOnly.prototype.__lookupGetter__('x').call(o), (o) => { o.x = 7; return read(o); }, (o) => { o.y = '8'; return read(o); }, (o) => JSON.stringify(o), (o) => { o.x = 0.25; return read(o); }];
    );
    try page.expectText("theirs.every(([o], i) => Object.getPrototypeOf(o) === [W.DOMRect, W.DOMPoint][i].prototype && !(o instanceof DOMRect))", "true");
    try page.expectText("theirs.map(([a, b]) => steps.slice(0, 3).map((step) => tries(() => step(a)) === tries(() => step(b)) ? '' : tries(() => step(a)) + ' for ' + tries(() => step(b))).join('')).join('') || 'the same'", "the same");
    try page.run("frame.remove();");
    try page.collect();
    // What it has of its own needs no realm.
    try page.expectText("theirs.map(([o]) => read(o)).join(' ')", "7,2.5,3,10,, 7,2.5,,,3,1");
    // Two more, of the constructors that outlived it.
    try page.expectText("[new (theirs[0][0].constructor)(1, 2, 3).right, tries(() => theirs[1][0].x = 3)].join()", "4,3");
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(kept_page.markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_numbers__", false);
    try expectIn(world, "for (let i = 0; i < 3; i++) new DOMRect(); [new DOMRect(1, 2, 3, 4).right, JSON.stringify(new DOMPoint(1.5))].join()", "4,{\"x\":1.5,\"y\":0,\"z\":0,\"w\":1}");
    try expectIn(world, "globalThis.got = []; document.addEventListener('hand', (e) => { got.push(e.detail); }); 'ok'", "ok");
    try page.run("new DOMRect(); globalThis.handed = new DOMRect(1, 2.5, -3, 4); handed.mine = 'page'; document.dispatchEvent(new CustomEvent('hand', { detail: handed }));");
    // The world's own object of the page's rectangle: the same numbers, whichever of the two is written.
    try expectIn(world, "const r = got[0]; [Object.getPrototypeOf(r) === DOMRect.prototype, r.mine === undefined, r.y, r.left, (r.x = 10, r.right)].join()", "true,true,2.5,-2,10");
    try page.expectText("[handed.x, handed.left, handed.mine, (handed.width = 1, handed.right)].join()", "10,7,page,11");
    try expectIn(world, "r.right", "11");
}

test "node650: a page's object of numbers is one platform object to an isolated world and to the page" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}
