//! What a dictionary's conversion costs follows what script gave, not what the interface names (GitHub #843; v8_wrapper.cpp
//! "WHAT AN OPTIONS OBJECT GIVES").
//!
//! MouseEventInit names some thirty members, its inherited dictionaries' among them, and `new MouseEvent(type, {
//! relatedTarget })` asked the object for each: thirty property reads, 22,000 of the 36,000 instructions of the event and its
//! dispatch. A plain object is asked for its own names instead, once for all the objects made like it, and read for what it
//! gives.
//!
//! What this file pins:
//! - it engages: a plain object is asked one by one for nothing it has not;
//! - what is no plain object is asked for every member, as ever;
//! - what runs the page's script is read as it was: an accessor, an inherited member, a number given as an object, a proxy,
//!   an instance of a class. The order is WebIDL 3.2.18's, each member sees what the script of those before it did, and what
//!   script throws, and what the binding throws, is the page's;
//! - what a page does to its objects and to Object.prototype is seen by the next conversion;
//! - a shape is learned once between two collections, whichever realm converts;
//! - at the stack's end the page sees its own RangeError or its event.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Twice, as a type of few members wants before it learns a shape.
fn twice(comptime made: []const u8) []const u8 {
    return "for (let i = 0; i < 2; i++) " ++ made ++ "; 'ok'";
}

/// The members a type of few has: what one conversion after a collection asks for one by one.
const few = 8;

test "#843: a plain object is asked one by one for nothing it does not give" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "{}",                                                 "{ relatedTarget: el }",                    "{ bubbles: true, cancelable: true }",
        "{ detail: 3, view: window, clientX: i }",            "{ button: 1, buttons: 4, altKey: true }",  "Object.assign({}, { button: 1 }, { clientX: i })",
        "Object.defineProperty({}, 'clientX', { value: 8 })", "{ relatedTarget: undefined, clientY: 5 }", "{ detail: '7', relatedTarget: el, screenX: 1 }",
        "{ nobody: 1, knows: 2, these: 3, button: 1 }",       "{ ['of' + i % 9]: 1, button: 2 }",         "Object.freeze({ button: 1 })",
    }) |given| {
        const before = try fixture.counter("dictionary_member_gets");
        try fixture.expectOk(comptime loopOf("if (new MouseEvent('x', " ++ given ++ ").type === 'x') k++;"));
        const asked = try fixture.counter("dictionary_member_gets") - before;
        errdefer std.debug.print("{s}: {d} members asked one by one\n", .{ given, asked });
        try testing.expectEqual(@as(i64, 0), asked);
    }
}

/// A thousand calls, each with an options object made like the others, and how many members were read where such an object has
/// them, a call: a collection or a report may be owed at a few.
fn inPlace(fixture: *Fixture, comptime call: []const u8) !i64 {
    try fixture.expectOk(comptime twice(call));
    const before = try fixture.counter("dictionary_members_in_place");
    try fixture.expectOk("for (let i = 0; i < 1000; i++) " ++ call ++ "; 'ok'");
    return @divTrunc(try fixture.counter("dictionary_members_in_place") - before + 500, 1000);
}

test "node650: what a plain object gives is read where the object has it, with no question of the engine's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // As a literal has them, as assignments left them - the last of twelve beside the object, for it has room for four -, and as a page
    // froze or hid them. A member that it does not give is none.
    try fixture.expectOk("globalThis.grown = (last) => { const o = {}; for (let i = 0; i < 11; i++) o['of' + i] = i; o.bubbles = last; return o; }; globalThis.target = new EventTarget(); 'ok'");
    inline for (.{
        .{ "new Event('x', { bubbles: true })", 1 },
        .{ "new Event('x', { bubbles: true, cancelable: i % 2, nobody: 1 })", 2 },
        .{ "new Event('x', grown(true))", 1 },
        .{ "new Event('x', Object.freeze({ bubbles: 1, composed: 'yes' }))", 2 },
        .{ "new Event('x', Object.defineProperty({}, 'bubbles', { value: 1 }))", 1 },
        .{ "new CustomEvent('x', { detail: i })", 1 },
        .{ "new CustomEvent('x', { detail: i + 0.5 })", 1 },
        .{ "new CustomEvent('x', { detail: { of: i }, bubbles: true })", 2 },
        .{ "new CustomEvent('x', { detail: 'text ' + i })", 1 },
        .{ "new MouseEvent('x', { button: 1, clientX: i, relatedTarget: el, bubbles: true })", 4 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqual(@as(i64, case[1]), try inPlace(&fixture, case[0]));
    }
}

test "node650: a member read where it lies is the one the page wrote last, and stays that when the page writes the next" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
        \\  const detail = (o) => new CustomEvent('x', o).detail, held = {};
        \\  // One object of each kind of place, whose member goes from kind to kind: a small integer, a double in a box of the object's own, a
        \\  // text, an object, nothing.
        \\  const literal = { bubbles: true, detail: 0 }, grown = {}; for (let i = 0; i < 20; i++) grown['of' + i] = i; grown.detail = 0;
        \\  const values = [1, -5, 2.5, 3.5, NaN, -0, 2 ** 31, 2 ** 40, 'text', '', held, null, undefined, true, false, Symbol.iterator, 10n ** 30n, () => 1];
        \\  for (const o of [literal, grown]) for (let round = 0; round < 4; round++) for (const v of values) { o.detail = v; is('a value written', detail(o), v === undefined ? null : v); }
        \\  // What an event was given is not the object's any more: a double written over in its box, too.
        \\  for (const make of [(v) => ({ detail: v }), (v) => { const o = {}; for (let i = 0; i < 20; i++) o['of' + i] = i; o.detail = v; return o; }]) for (let i = 0; i < 40; i++) {
        \\    const o = make(i + 0.25), event = new CustomEvent('x', o); o.detail = i + 0.5; is('the double it had', event.detail, i + 0.25); is('the one it has', detail(o), i + 0.5);
        \\    const given = { clientX: i, movementX: i + 0.75, relatedTarget: el }, mouse = new MouseEvent('x', given); given.movementX = 0.125; is('a double of three members', mouse.movementX + mouse.clientX, 2 * i + 0.75);
        \\  }
        \\  // Maps with many children, whose objects have the member at another place each.
        \\  for (let n = 0; n < 40; n++) for (let i = 0; i < 4; i++) { const o = {}; for (let k = 0; k < n; k++) o['p' + k] = k; o.detail = 'at ' + n; for (let k = 0; k < i; k++) o['q' + k] = k; is('at each place', detail(o), 'at ' + n); }
        \\  // An instance of a class of the page's, whose room V8 takes back from the later ones.
        \\  class Mine { constructor(v) { this.a = 1; this.detail = v; } } Object.setPrototypeOf(Mine.prototype, null);
        \\  for (let i = 0; i < 100; i++) is('of a class', detail(new Mine('n' + i)), 'n' + i);
        \\  return bad.length ? bad.slice(0, 8).join('; ') : 'ok';
        \\})()
    );
    // And with collections between: what is known of a map goes with each.
    try fixture.expectOk("globalThis.many = Array.from({ length: 200 }, (_, n) => { const o = {}; for (let k = 0; k < n % 30; k++) o['r' + k] = k; o.detail = { n }; return o; }); 'ok'");
    for (0..3) |_| {
        try fixture.collect();
        try fixture.expectOk("for (let round = 0; round < 3; round++) many.forEach((o, n) => { if (new CustomEvent('x', o).detail !== o.detail || o.detail.n !== n) throw new Error('another: ' + n); }); 'ok'");
    }
}

test "#843: a page's first options objects are not asked for each member either" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const before = try fixture.counter("dictionary_member_gets");
    try fixture.expectOk("for (let i = 0; i < 20; i++) new MouseEvent('x', { button: 1, clientX: i }); 'ok'");
    const asked = try fixture.counter("dictionary_member_gets") - before;
    errdefer std.debug.print("{d} members asked one by one\n", .{asked});
    // No more than one conversion's.
    try testing.expect(asked <= 40);
}

test "#843: the small dictionaries of every page have one too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (.{
        "new Event('x', { bubbles: true })",
        "new CustomEvent('x', { detail: i })",
        "new MutationObserver(() => {}).observe(el, { attributes: true })",
    }) |made| {
        try fixture.expectOk(comptime twice(made));
        const before = try fixture.counter("dictionary_member_gets");
        try fixture.expectOk(comptime loopOf(made ++ "; k++;"));
        const asked = try fixture.counter("dictionary_member_gets") - before;
        errdefer std.debug.print("{s}: {d} members asked one by one\n", .{ made, asked });
        try testing.expect(asked <= few);
    }
}

test "#843: what is no plain object is asked for every member" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.Given = class { constructor() { this.button = 1; } }; globalThis.gone = () => { const o = { a: 1, b: 2, button: 1 }; delete o.a; return o; }; 'ok'");
    inline for (.{ "Object.create(null)", "gone()", "new Given()", "new Proxy({ button: 1 }, {})", "Object.create({ button: 1 })", "Object.assign([], { button: 1 })", "Object.assign(() => {}, { button: 1 })", "Object.fromEntries(Array.from({ length: 200 }, (_, n) => ['n' + n, n]))" }) |given| {
        const before = try fixture.counter("dictionary_member_gets");
        try fixture.expectOk(comptime loopOf("if (new MouseEvent('x', " ++ given ++ ").type === 'x') k++;"));
        const asked = try fixture.counter("dictionary_member_gets") - before;
        errdefer std.debug.print("{s}: {d} members asked one by one\n", .{ given, asked });
        try testing.expect(asked >= 100 * 25);
    }
}

test "#843: what a page does to its objects and to Object.prototype is seen by the next conversion" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], check = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got); };
        \\  const x = (o) => new MouseEvent('x', o).clientX, one = () => ({ button: 1 }), warm = () => { for (let i = 0; i < 5; i++) check('before', x(one()), 0); };
        \\  warm();
        \\  Object.prototype.clientX = 5; check('added above', x(one()), 5);
        \\  Object.prototype.clientX = 6; check('changed above', x(one()), 6);
        \\  delete Object.prototype.clientX; check('gone from above', x(one()), 0); warm();
        \\  Object.defineProperty(Object.prototype, 'clientX', { configurable: true, get() { return this.button + 6; } }); check('an accessor above', x(one()), 7);
        \\  delete Object.prototype.clientX; warm();
        \\  const o = one(); check('as made', x(o), 0);
        \\  o.clientX = 8; check('added', x(o), 8);
        \\  Object.defineProperty(o, 'clientX', { get() { return 9; } }); check('made an accessor', x(o), 9);
        \\  delete o.clientX; check('deleted', x(o), 0);
        \\  const p = one(); check('as made', x(p), 0); Object.setPrototypeOf(p, { clientX: 10 }); check('another prototype', x(p), 10);
        \\  const above = Object.create(null), q = Object.create(above); q.button = 1; for (let i = 0; i < 5; i++) check('an empty one above', x(q), 0);
        \\  above.clientX = 11; check('added to that one', x(q), 11);
        \\  const deep = { a: 1 }; Object.setPrototypeOf(deep, null); const r = Object.setPrototypeOf(one(), deep); for (let i = 0; i < 5; i++) check('a made one above', x(r), 0);
        \\  deep.clientX = 12; check('added to the made one', x(r), 12); delete deep.clientX; check('deleted there', x(r), 0);
        \\  Object.setPrototypeOf(deep, { clientX: 13 }); check('one above the one above', x(r), 13);
        \\  const both = (v) => ({ button: 1, clientX: v }); for (const v of [1, 2.5, -7, '4', null, true, { valueOf: () => 14 }, undefined]) check('a value of every kind ' + typeof v, x(both(v)), Math.trunc(Number(v ?? 0)));
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
    // And across collections, which may put another map where one was.
    for (0..3) |_| {
        try fixture.expectOk("globalThis.shapes = Array.from({ length: 300 }, (_, i) => ({ ['p' + i]: 1, clientX: i })); shapes.every((o, i) => new MouseEvent('x', o).clientX === i) ? 'ok' : 'one gave another'");
        try fixture.expectOk("shapes = null; 'ok'");
        try fixture.collect();
        try fixture.expectOk("globalThis.shapes = Array.from({ length: 300 }, (_, i) => ({ ['q' + i]: 1, clientY: i, clientX: 0 })); shapes.every((o, i) => ((e) => e.clientY === i && e.clientX === 0)(new MouseEvent('x', o))) ? 'ok' : 'one gave another'");
    }
}

/// `seen(name)`: what one conversion shows of itself: what script it ran, in what order, and what it made or threw.
const scenarios =
    \\globalThis.log = [];
    \\const say = (name, value) => { log.push(name); return value; };
    \\const spy = { has(t, k) { log.push('has ' + String(k)); return Reflect.has(t, k); }, get(t, k, r) { log.push('get ' + String(k)); return Reflect.get(t, k, r); }, getOwnPropertyDescriptor(t, k) { log.push('own ' + String(k)); return Reflect.getOwnPropertyDescriptor(t, k); }, getPrototypeOf(t) { log.push('proto'); return Reflect.getPrototypeOf(t); } };
    \\class Init { get bubbles() { return say('bubbles', true); } get clientX() { return say('clientX', 11); } }
    \\const event = new MouseEvent('y', { clientX: 15, relatedTarget: el });
    \\const inPrototype = (descriptor) => { Object.defineProperty(Object.prototype, 'clientX', { configurable: true, ...descriptor }); return { bubbles: true, clientY: 2 }; };
    \\const mouse = {
    \\  nothing: () => ({}),
    \\  everyKind: () => ({ bubbles: 1, detail: '4', view: window, altKey: true, button: 2.9, clientX: -7.5, relatedTarget: el }),
    \\  undefinedAndNull: () => ({ bubbles: undefined, detail: null, view: null, clientX: undefined, relatedTarget: null }),
    \\  accessors: () => ({ get altKey() { return say('altKey', 1); }, clientX: 3, get bubbles() { return say('bubbles', 1); }, get clientY() { return say('clientY', 4); } }),
    \\  accessorChangesLater: () => ({ clientY: 9, get bubbles() { log.push('bubbles'); this.clientX = 7; delete this.clientY; return 1; } }),
    \\  accessorChangesPrototype: () => ({ get bubbles() { log.push('bubbles'); Object.setPrototypeOf(this, { get clientX() { return say('up', 5); } }); return 1; } }),
    \\  accessorPutsAccessor: () => ({ get bubbles() { log.push('bubbles'); Object.defineProperty(this, 'clientX', { get: () => say('clientX', 8) }); return 1; } }),
    \\  numberChangesLater: () => { const o = { button: { valueOf() { log.push('button'); o.clientY = 5; delete o.clientX; return 2; } }, clientX: 1 }; return o; },
    \\  numbersByScript: () => ({ clientX: { valueOf: () => say('clientX', 3) }, detail: { [Symbol.toPrimitive]: () => say('detail', '6') }, clientY: { toString: () => say('clientY', '9') } }),
    \\  inherited: () => inPrototype({ value: 4 }),
    \\  inheritedAccessor: () => inPrototype({ get() { return say(this.clientY === 2 ? 'clientX of it' : 'of another', 6); } }),
    \\  setterAlone: () => Object.defineProperty({ clientY: 1 }, 'clientX', { set() {} }),
    \\  notEnumerable: () => Object.defineProperty({}, 'clientX', { value: 8 }),
    \\  noPrototype: () => Object.assign(Object.create(null), { clientX: 12 }),
    \\  instance: () => new Init(),
    \\  proxy: () => new Proxy({ clientX: 13, bubbles: true }, spy),
    \\  aboveAProxy: () => Object.assign(Object.create(new Proxy({ clientX: 13 }, spy)), { clientY: 14 }),
    \\  anEvent: () => event,
    \\  anArray: () => Object.assign([1, 2], { clientX: 16 }),
    \\  aFunction: () => Object.assign(() => {}, { clientX: 17 }),
    \\  theArguments: () => (function () { arguments.clientX = 18; return arguments; })(1, 2),
    \\  accessorThrows: () => ({ get clientX() { return say('clientX'), notThere; }, get clientY() { return say('clientY', 1); } }),
    \\  numberThrows: () => ({ clientX: { valueOf() { log.push('clientX'); throw 'thrown'; } }, get clientY() { return say('clientY', 1); } }),
    \\  numberIsNone: () => ({ clientX: Symbol('s'), get clientY() { return say('clientY', 1); } }),
    \\  numberIsBig: () => ({ clientX: 1n, get clientY() { return say('clientY', 1); } }),
    \\  noNumber: () => ({ clientX: Object.create(null), get clientY() { return say('clientY', 1); } }),
    \\  noTarget: () => ({ relatedTarget: 5, get screenX() { return say('screenX', 1); }, get bubbles() { return say('bubbles', 1); } }),
    \\  noWindow: () => ({ view: {}, get which() { return say('which', 1); } }),
    \\  noWindowThenAThrow: () => ({ view: {}, clientX: { valueOf() { return say('clientX', 1); } }, screenX: Symbol('s') }),
    \\  textByScript: () => ({ view: window, detail: { valueOf: () => say('detail', 3) }, relatedTarget: el, screenX: { valueOf: () => say('screenX', 4) } }),
    \\  aNumber: () => 5,
    \\};
    \\const rejection = {
    \\  required: () => ({ promise: Promise.resolve(1), reason: 'r' }),
    \\  requiredByAccessor: () => ({ get promise() { return say('promise', Promise.resolve(1)); }, get bubbles() { return say('bubbles', 1); }, get reason() { return say('reason', 'r'); } }),
    \\  requiredMissing: () => ({ get reason() { return say('reason', 1); } }),
    \\  requiredUndefined: () => ({ promise: undefined, get reason() { return say('reason', 1); } }),
    \\};
    \\const key = {
    \\  texts: () => ({ key: 'a', code: 'KeyA', location: 2, repeat: true }),
    \\  textsOfOthers: () => ({ key: 5, code: true, location: '3' }),
    \\  textsByScript: () => { const o = { key: { toString() { log.push('key'); o.location = 7; return 'b'; } }, code: { toString: () => say('code', 'C') }, location: 1 }; return o; },
    \\  aText: () => ({ code: Symbol('s'), key: { toString: () => say('key', 'b') } }),
    \\};
    \\const pointer = {
    \\  finite: () => ({ height: 2.5, pressure: 0.5, get twist() { return say('twist', 3); } }),
    \\  notFinite: () => ({ height: NaN, get twist() { return say('twist', 3); } }),
    \\  notFiniteThenAThrow: () => ({ height: Infinity, twist: { valueOf() { return say('twist', 3); } } }),
    \\};
    \\// The same properties, kept in a dictionary of the object's own: it is asked for each member.
    \\const byDictionary = (o) => { if (typeof o === 'object' && Object.getPrototypeOf(o) === Object.prototype) { o.made1 = 1; o.made2 = 1; delete o.made1; delete o.made2; } return o; };
    \\const seen = (make, given, show, one_by_one) => {
    \\  let init, made;
    \\  try { init = given(); if (one_by_one) byDictionary(init); log.length = 0; made = show(make(init)); }
    \\  catch (e) { made = (typeof e === 'string' ? '' : e instanceof TypeError ? 'TypeError of this realm: ' : e instanceof ReferenceError ? 'ReferenceError of this realm: ' : 'of another: ') + (e.message ?? e); }
    \\  finally { delete Object.prototype.clientX; }
    \\  return log.join(',') + ' -> ' + made;
    \\};
    \\const showMouse = (e) => [e.bubbles, e.cancelable, e.detail, e.view === window, e.altKey, e.button, e.clientX, e.clientY, e.relatedTarget === el].join();
    \\globalThis.all = (one_by_one) => {
    \\  const lines = {};
    \\  for (const name of Object.keys(mouse)) lines[name] = seen((init) => new MouseEvent('x', init), mouse[name], showMouse, one_by_one);
    \\  for (const name of Object.keys(rejection)) lines[name] = seen((init) => new PromiseRejectionEvent('x', init), rejection[name], (e) => [e.bubbles, e.promise instanceof Promise, e.reason].join(), one_by_one);
    \\  for (const name of Object.keys(key)) lines[name] = seen((init) => new KeyboardEvent('x', init), key[name], (e) => [e.key, e.code, e.location, e.repeat].join(), one_by_one);
    \\  for (const name of Object.keys(pointer)) lines[name] = seen((init) => new PointerEvent('x', init), pointer[name], (e) => [e.height, e.pressure, e.twist].join(), one_by_one);
    \\  return lines;
    \\};
    \\globalThis.different = (before, after) => { const which = Object.keys(before).filter((name) => before[name] !== after[name]).map((name) => name + ': ' + before[name] + ' | ' + after[name]); return which.length ? which.join('\n') : 'ok'; };
    \\'ok'
;

test "#843: the page's script runs in the order it did, and sees and throws what it did" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("(() => { " ++ scenarios ++ "; })(); 'ok'");
    const asked = try fixture.counter("dictionary_member_gets");
    const learned = try fixture.counter("dictionary_shapes_learned");
    try fixture.expectOk("globalThis.before = all(true); 'ok'");
    try testing.expect(try fixture.counter("dictionary_member_gets") - asked >= 1000);
    try testing.expectEqual(learned, try fixture.counter("dictionary_shapes_learned"));
    // What the specification says of some of them, so that both are not wrong alike.
    try fixture.expectOk(
        \\different({
        \\  accessors: 'bubbles,altKey,clientY -> true,false,0,false,true,0,3,4,false',
        \\  accessorChangesLater: 'bubbles -> true,false,0,false,false,0,7,0,false',
        \\  accessorChangesPrototype: 'bubbles,up -> true,false,0,false,false,0,5,0,false',
        \\  accessorPutsAccessor: 'bubbles,clientX -> true,false,0,false,false,0,8,0,false',
        \\  numberChangesLater: 'button -> false,false,0,false,false,2,0,5,false',
        \\  numbersByScript: 'detail,clientX,clientY -> false,false,6,false,false,0,3,9,false',
        \\  inherited: ' -> true,false,0,false,false,0,4,2,false',
        \\  inheritedAccessor: 'clientX of it -> true,false,0,false,false,0,6,2,false',
        \\  notEnumerable: ' -> false,false,0,false,false,0,8,0,false',
        \\  noPrototype: ' -> false,false,0,false,false,0,12,0,false',
        \\  instance: 'bubbles,clientX -> true,false,0,false,false,0,11,0,false',
        \\  accessorThrows: 'clientX -> ReferenceError of this realm: notThere is not defined',
        \\  numberThrows: 'clientX -> thrown',
        \\  requiredByAccessor: 'bubbles,promise,reason -> true,true,r',
        \\  texts: ' -> a,KeyA,2,true',
        \\  textsOfOthers: ' -> 5,true,3,false',
        \\  textsByScript: 'code,key -> b,C,7,false',
        \\  finite: 'twist -> 2.5,0.5,3',
        \\}, before)
    );
    try fixture.expectOk("before.requiredMissing.startsWith(' -> TypeError of this realm') && before.requiredUndefined.startsWith(' -> TypeError of this realm') && before.numberIsNone.startsWith(' -> TypeError of this realm') && before.notFinite.startsWith(' -> TypeError of this realm') && before.notFiniteThenAThrow.startsWith(' -> TypeError of this realm') && before.noWindow.startsWith(' -> TypeError of this realm') && before.noTarget.startsWith('bubbles -> TypeError of this realm') && before.proxy.startsWith('get bubbles,get cancelable,get composed,') && !before.proxy.includes('has ') ? 'ok' : JSON.stringify(before)");
    // At first sight, at the second, and of shapes that are known.
    for (0..4) |_| try fixture.expectOk("different(before, all(false))");
    try testing.expect(try fixture.counter("dictionary_shapes_learned") - learned >= 20);
    // And among more shapes than a type keeps.
    try fixture.expectOk("for (let i = 0; i < 400; i++) new MouseEvent('x', { ['k' + i % 40]: 1, button: 1 }); different(before, all(false))");
}

/// The collections of either kind so far.
fn collections(fixture: *Fixture) !i64 {
    return try fixture.counter("minor_gc_count") + try fixture.counter("full_gc_count");
}

test "#843: a shape is learned once between two collections, whichever realm converts" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.like = () => ({ button: 1 }); globalThis.frame = document.body.appendChild(document.createElement('iframe')); 'ok'");
    var learned = try fixture.counter("dictionary_shapes_learned");
    var before = try collections(&fixture);
    try fixture.expectOk("for (let i = 0; i < 1000; i++) new MouseEvent('x', like()); 'ok'");
    var made = try fixture.counter("dictionary_shapes_learned") - learned;
    try testing.expect(made >= 1 and made <= 1 + try collections(&fixture) - before);
    // The objects are the page's, the constructor another realm's: the same type, and the same shape.
    learned += made;
    before = try collections(&fixture);
    try fixture.expectOk("for (let i = 0; i < 1000; i++) new frame.contentWindow.MouseEvent('x', like()); 'ok'");
    made = try fixture.counter("dictionary_shapes_learned") - learned;
    try testing.expect(made <= try collections(&fixture) - before);
}

test "#843: at the stack's end the page sees its event or its own RangeError" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let deepest = 0, made = 0, refused = 0;
        \\  const odd = [];
        \\  const look = () => {
        \\    try { const e = new MouseEvent('x', { button: 1, clientX: 5 }); if (e.button === 1 && e.clientX === 5) made++; else odd.push('an event of ' + e.button); }
        \\    catch (e) { if (e instanceof RangeError) refused++; else odd.push(String(e)); }
        \\  };
        \\  // V8 compiles a function at its first call and asks for 40 KB of stack to do it, more than four hundred frames of a
        \\  // down() it has optimized meanwhile give back: a look() it has not compiled yet throws at every one of them.
        \\  look(); made = refused = 0;
        \\  const down = (depth) => {
        \\    deepest = depth;
        \\    try { down(depth + 1); } catch (e) { if (!(e instanceof RangeError)) odd.push(String(e)); }
        \\    // How deep a frame is, is V8's: as many as it takes for one event, and four hundred at least.
        \\    if (deepest - depth < 400 || made === 0) look();
        \\  };
        \\  down(0);
        \\  return odd.length === 0 && made > 0 ? 'ok' : odd.slice(0, 3).join() + ' made ' + made + ' refused ' + refused;
        \\})()
    );
}
