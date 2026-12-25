//! The `stack` of an exception that a script made (GitHub #928).
//!
//! V8 went over the frames of the stack for each `new DOMException()`, as for an Error, and gave each a property of its own: 6,800 of
//! 8,700 instructions. An exception keeps where it was made now, one record for all that the same calls make, and `stack` is the accessor of
//! Error.prototype (engines/v8 v8_wrapper.cpp, "WHERE A SCRIPT MADE AN EXCEPTION"; https://tc39.es/proposal-error-stack-accessor/).
//!
//! What this file pins:
//! - what script can tell of the accessor, and that an Error's own `stack` and Error.captureStackTrace() are what they were;
//! - V8 is asked once for all the exceptions that the same calls make between two collections, or twice;
//! - the text names the functions and the places that an Error's names which is made at the same place by the same calls, whatever code V8
//!   runs for them: a walk of random calls through many kinds of functions, with collections in between; and what it has not of an Error's;
//! - a page's Error.stackTraceLimit is heeded each time;
//! - the records go with the exceptions, and an exception of a frame that is gone still says where it was made.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

test "node650: the stack of an exception that a script makes is the accessor of Error.prototype" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], is = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\  const thrown = (call) => { try { call(); return 'nothing'; } catch (e) { return e; } };
        \\  const d = Object.getOwnPropertyDescriptor(Error.prototype, 'stack');
        \\  is('an accessor', [typeof d.get, typeof d.set, d.enumerable, d.configurable, d.get.name, d.set.name, d.get.length, d.set.length].join(), 'function,function,false,true,get stack,set stack,0,1');
        \\  is('no constructor', thrown(() => new d.get()) instanceof TypeError, true);
        \\  for (const e of [new DOMException('m', 'AbortError'), new DOMException(), new QuotaExceededError('m'), new (class Mine extends DOMException {})('m')]) {
        \\    is('its own', Object.getOwnPropertyNames(e).join(), '');
        \\    is('a String', typeof e.stack, 'string');
        \\    is('the same', e.stack, d.get.call(e));
        \\    is('its first line', e.stack.split('\n')[0], String(e));
        \\    is('its calls', /\n    at /.test(e.stack), true);
        \\  }
        \\  is("DOMException.prototype's", Object.hasOwn(DOMException.prototype, 'stack'), false);
        \\  // Written, it is a data property of the object's own.
        \\  const e = new DOMException('m', 'SyntaxError'); e.stack = 'mine';
        \\  is('written', JSON.stringify(Object.getOwnPropertyDescriptor(e, 'stack')), '{"value":"mine","writable":true,"enumerable":true,"configurable":true}');
        \\  e.stack = 'again'; is('written again', e.stack, 'again'); delete e.stack; is('its own again', e.stack.split('\n')[0], 'SyntaxError: m');
        \\  is('not to be written', thrown(() => { 'use strict'; Object.freeze(new DOMException()).stack = ''; }) instanceof TypeError, true);
        \\  d.set.call(Error.prototype, 'mine'); is("the prototype's", typeof Object.getOwnPropertyDescriptor(Error.prototype, 'stack').get, 'function');
        \\  Error.captureStackTrace(e); is('captured', Object.hasOwn(e, 'stack') && e.stack.split('\n')[0], 'SyntaxError: m');
        \\  // What is no error has none, and the objects of a page's own classes have what they are given.
        \\  is('an object', d.get.call({}), undefined); is('an heir', Object.create(Error.prototype).stack, undefined); is('a node', d.get.call(document), undefined);
        \\  function Old(message) { this.message = message; this.stack = new Error(message).stack; } Old.prototype = Object.create(Error.prototype);
        \\  const old = new Old('old'); is('an old class', old.stack.startsWith('Error: old\n    at new Old ('), true);
        \\  function Without() { this.stack = undefined; } Without.prototype = Object.create(Error.prototype);
        \\  const without = new Without(); is('any value', Object.hasOwn(without, 'stack') && without.stack, undefined);
        \\  // An Error's own is V8's.
        \\  const error = new Error('m'); is('of an Error', Object.hasOwn(error, 'stack') && error.stack === d.get.call(error) && error.stack.startsWith('Error: m\n    at '), true);
        \\  delete error.stack; is('taken away', error.stack, '');
        \\  // One that the browser makes.
        \\  const made = thrown(() => document.createElement('')); is("the browser's", typeof made.stack + made.stack.split('\n')[0], 'string' + String(made));
        \\  return wrong.length ? wrong.join('\n') : 'ok';
        \\})()
    );
}

test "node650: V8 is asked once for the exceptions that the same calls make" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (A function's code changes while it is new to V8: the calls are not the same then.)
    const source = "globalThis.fail ??= (i) => new DOMException('m', 'AbortError'); (() => { let k = 0; for (let i = 0; i < 1000; i++) if (fail(i).code === 20) k++; return k === 1000 ? 'ok' : k; })()";
    for (0..3) |_| try fixture.expectOk(source);
    const made = try fixture.counter("script_traces_made");
    const shared = try fixture.counter("script_traces_shared");
    const collections = try fixture.counter("minor_gc_count") + try fixture.counter("full_gc_count");
    try fixture.expectOk(source);
    const over = try fixture.counter("minor_gc_count") + try fixture.counter("full_gc_count") - collections;
    const asked = try fixture.counter("script_traces_made") - made;
    errdefer std.debug.print("{d} times for a thousand, with {d} collections\n", .{ asked, over });
    // Each stack twice after each collection, and three more for the loop's own code.
    try testing.expect(asked <= 8 + 2 * over);
    try testing.expectEqual(1000, asked + try fixture.counter("script_traces_shared") - shared);
}

/// `walk(steps)`: as many random calls through functions of many kinds, a few dozen ways again and again, down to one place where an Error and
/// five exceptions are made; 'ok' when each exception's lines are the Error's.
const walk =
    \\globalThis.walk = (() => {
    \\  let state = 1; const random = (below) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % below; };
    \\  let way = [];
    \\  const make = () => { const made = []; for (const One of [Error, DOMException, DOMException, DOMException, DOMException, DOMException]) made.push(new One('m')); return made; };
    \\  function go(n) { return n === 0 ? make() : kinds[way[n - 1]](n - 1); }
    \\  globalThis.go = go; // (For the code of an indirect eval().)
    \\  class Shape { static still(n) { return go(n); } draw(n) { return go(n); } get got() { return go(this.n); } constructor(n) { this.n = n; } }
    \\  class Other extends Shape {}
    \\  class Made { constructor(n) { this.made = go(n); } }
    \\  const target = new EventTarget(); let heard; target.addEventListener('x', (e) => { heard = go(e.detail); });
    \\  const renamed = Object.defineProperty((n) => go(n), 'name', { value: 'another name' });
    \\  const kinds = [
    \\    function plain(n) { return go(n); }, (n) => go(n), (n) => Shape.still(n), (n) => new Shape(n).draw(n), (n) => new Other(n).draw(n), (n) => new Shape(n).got, (n) => new Made(n).made,
    \\    (n) => { let r; [1].forEach(() => { r = go(n); }); return r; }, (n) => [1].map(function mapped() { return go(n); })[0], (n) => { for (const r of (function* made() { yield go(n); })()) return r; },
    \\    (n) => eval('go(n)'), (0, eval)('(n) => go(n)\n//# sourceURL=https://example.test/other.js'), (n) => { target.dispatchEvent(new CustomEvent('x', { detail: n })); return heard; },
    \\    (n) => Reflect.apply(function applied() { return go(n); }, null, []), (n) => { try { throw 0; } catch { return go(n); } finally { heard = 0; } }, (n) => go.bind(null, n)(), renamed,
    \\    (n) => { let r; 'a'.replace('a', () => { r = go(n); return ''; }); return r; }, (n) => { let r; JSON.parse('1', () => { r = go(n); }); return r; }, (n) => { const f = () => go(n); return f(); },
    \\    (n) => new Proxy(go, { apply(f, self, given) { return f(...given); } })(n), (n) => { let r; ({ toString() { r = go(n); return ''; } }) + ''; return r; }, (n) => { let r; const p = new Promise(() => { r = go(n); }); return r; },
    \\  ];
    \\  // The functions' own names and where each goes on: without the class of a method's object and the name it was called by, where an eval()
    \\  // stands, V8's own functions and the async functions that wait.
    \\  const lines = (e) => e.stack.split('\n').slice(1).filter((line) => !/^ +at async /.test(line) && !/\(<anonymous>\)$/.test(line)).map((line) => {
    \\    const [, made = '', called, place, alone] = /^ +at (?:(new )?(.+?) \((.*)\)|(.*))$/.exec(line);
    \\    if (alone !== undefined) return alone;
    \\    const own = called.replace(/ \[as [^\]]+\]$/, ''), name = own.slice(own.lastIndexOf('.') + 1), at = place.replace(/^eval at .*, /, '');
    \\    return name === '<anonymous>' && !made ? at : made + name + ' ' + at;
    \\  });
    \\  const ways = Array.from({ length: 40 }, () => Array.from({ length: random(9) }, () => random(kinds.length)));
    \\  return (steps) => {
    \\    for (let step = 0; step < steps; step++) {
    \\      way = ways[random(ways.length)];
    \\      const [error, ...others] = go(way.length);
    \\      // (What a step drops makes young collections, which move what the words of a stack name.)
    \\      if (random(8) === 0) heard = Array.from({ length: 1000 }, () => new Array(100).fill(step));
    \\      const want = lines(error);
    \\      for (const e of others) {
    \\        if (Object.hasOwn(e, 'stack')) return 'its own';
    \\        const got = lines(e);
    \\        if (got.length < want.length || want.some((line, i) => line !== got[i])) return 'step ' + step + ', the way ' + way + '\nan exception:\n' + e.stack + '\nthe Error:\n' + error.stack;
    \\      }
    \\    }
    \\    return 'ok';
    \\  };
    \\})();
    \\'ok'
;

test "node650: an exception's stack says what an Error's says that the same calls make" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(walk);
    const shared = try fixture.counter("script_traces_shared");
    const young = try fixture.counter("minor_gc_count");
    for (0..30) |round| {
        errdefer std.debug.print("in round {d}\n", .{round});
        try fixture.expectOk("walk(50)");
        if (round % 4 == 3) try fixture.collect();
    }
    // From inside a microtask, a timer's callback and an async function that goes on.
    try fixture.expectOk("globalThis.later = []; Promise.resolve().then(() => later.push(walk(100))); (async () => { await 0; later.push(walk(100)); await 0; later.push(walk(100)); })(); 'ok'");
    try fixture.expectOk("later.join() === 'ok,ok,ok' ? 'ok' : later.join('\\n')");
    // Four of the five at the least are of a stack that was met before, but for those of a collection's.
    if (counts) try testing.expect(try fixture.counter("script_traces_shared") - shared > 1800);
    try testing.expect(try fixture.counter("minor_gc_count") > young);
}

test "node650: V8's own functions are in the stack of an exception that the browser makes, and not of one that a script makes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // [ruling node650-82]: `at Array.forEach (<anonymous>)` says nothing of the page, whose functions all stand with their places.
    try fixture.expectOk(
        \\(() => {
        \\  const source = 'let own, browsers;\nfunction each(list) {\n  list.forEach(function item() {\n    own = new DOMException("m", "AbortError");\n    try { document.createElement(""); } catch (e) { browsers = e; }\n  });\n}\neach([1]);\n[own, browsers]\n//# sourceURL=https://example.test/page.js';
        \\  for (let i = 0; i < 5; i++) {
        \\    const [own, browsers] = (0, eval)(source).map((e) => e.stack.split('\n').map((line) => line.trim()));
        \\    const place = 'https://example.test/page.js:', shown = own.slice(0, 4).join('|') + '\n' + browsers.slice(1, 5).join('|');
        \\    const wanted = `AbortError: m|at item (${place}4:11)|at each (${place}3:8)|at eval (${place}8:1)\nat item (${place}5:20)|at Array.forEach (<anonymous>)|at each (${place}3:8)|at eval (${place}8:1)`;
        \\    if (shown !== wanted) return shown + '\nfor\n' + wanted;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "node650: a page's Error.stackTraceLimit is heeded by each exception" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const deep = (n) => n === 0 ? new DOMException('m') : deep(n - 1), calls = () => deep(20).stack.split('\n').length - 1, got = [];
        \\  const each = (limit) => { Error.stackTraceLimit = limit; for (let i = 0; i < 20; i++) { const n = calls(); if (got.at(-1) !== n) got.push(n); } };
        \\  for (const limit of [10, 3, 0, -5, 15, 2.5, 'x', 7, Infinity]) each(limit);
        \\  const all = got.pop(); if (all < 21) return 'without a limit ' + all;
        \\  delete Error.stackTraceLimit; for (let i = 0; i < 20; i++) if (calls() !== 0) return 'with none there';
        \\  let asked = 0; Object.defineProperty(Error, 'stackTraceLimit', { get() { asked++; return 4; }, configurable: true }); for (let i = 0; i < 20; i++) if (calls() !== 0) return 'of an accessor';
        \\  Object.defineProperty(Error, 'stackTraceLimit', { value: 5, writable: true, configurable: true }); got.push(calls());
        \\  return got.join() === '10,3,0,15,2,0,7,5' && asked === 0 ? 'ok' : got.join() + ' ' + asked;
        \\})()
    );
}

test "node650: where a script made an exception goes with the last exception that was made there" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.collect();
    const before = try fixture.counter("script_traces_alive");
    try fixture.expectOk("globalThis.kept = null; (() => { for (let i = 0; i < 50; i++) kept = new DOMException('m'); })(); kept = null; 'ok'");
    try fixture.collectAll();
    try testing.expectEqual(before, try fixture.counter("script_traces_alive"));
    // Three hundred places, each with exceptions that live.
    try fixture.expectOk("globalThis.kept = []; for (let i = 0; i < 300; i++) { const f = new Function('return new DOMException(\"m\")\\n//# sourceURL=https://example.test/' + i + '.js'); for (let j = 0; j < 4; j++) kept.push(f()); } 'ok'");
    try testing.expect(try fixture.counter("script_traces_alive") >= before + 300);
    try fixture.collect();
    try fixture.expectOk("kept.every((e, i) => e.stack.includes('https://example.test/' + (i >> 2) + '.js:')) ? 'ok' : 'another place'");
    // Nor does the isolate keep one that it has seen again: it names the scripts of a page that may be gone.
    try fixture.expectOk("kept = null; 'ok'");
    try fixture.collectAll();
    try testing.expectEqual(before, try fixture.counter("script_traces_alive"));
}

test "node650: an exception of a frame that is gone says where it was made" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.theirs = (() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), inside = frame.contentWindow;
        \\  inside.eval('function makes() { return new DOMException("m", "AbortError"); }');
        \\  const made = Array.from({ length: 10 }, () => inside.makes()); frame.remove(); return made;
        \\})();
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk("theirs.every((e) => /^AbortError: m\\n    at makes \\(/.test(e.stack)) ? 'ok' : theirs[0].stack");
}
