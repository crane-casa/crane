//! node650 (GitHub #650): the functions WebIDL makes for members - an
//! attribute's getter and setter, an operation, a namespace's, a static one,
//! an iterator's - are built-in functions that are no constructors.
//!
//! WebIDL 3.7.6 makes each by CreateBuiltinFunction(steps, length, name, « »,
//! realm), and ECMA-262 10.3.4 gives such a function a `length` and a `name`
//! and neither [[Construct]] nor a `prototype`. Crane made most of them from
//! a FunctionTemplate as V8 hands one out - a constructor with a `prototype`
//! object: at 86b56a3d9 `new console.log()` constructed an object, every
//! attribute getter and setter had a `prototype`, and CSS.escape, console.log
//! and an iterator's next were named "".

const std = @import("std");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

/// `check(what, f, name, length)` notes what `f` is that a member function is
/// not; `answer()` is "ok" when nothing was noted. Reflect.construct asks for
/// newTarget's [[Construct]] first (ECMA-262 28.1.2 step 3) and `f` never
/// runs.
const helpers =
    \\const bad = [];
    \\const check = (what, f, name, length) => {
    \\  if (typeof f !== 'function') { bad.push(what + ' is ' + typeof f); return; }
    \\  if (f.name !== name) bad.push(what + ' is named ' + JSON.stringify(f.name));
    \\  if (f.length !== length) bad.push(what + ' has length ' + f.length);
    \\  if (Object.hasOwn(f, 'prototype')) bad.push(what + ' has a prototype');
    \\  let constructs = true;
    \\  try { Reflect.construct(Object, [], f); } catch (e) { constructs = false; }
    \\  if (constructs) bad.push(what + ' is a constructor');
    \\};
    \\const operation = (what, object, name, length) => {
    \\  const d = Object.getOwnPropertyDescriptor(object, name);
    \\  if (!d) { bad.push('no ' + what + '.' + name); return; }
    \\  if (!d.writable || !d.enumerable || !d.configurable) bad.push(what + '.' + name + ' is ' + JSON.stringify(d));
    \\  check(what + '.' + name, d.value, name, length);
    \\};
    \\const attribute = (what, object, name, writable) => {
    \\  const d = Object.getOwnPropertyDescriptor(object, name);
    \\  if (!d) { bad.push('no ' + what + '.' + name); return; }
    \\  if (!d.enumerable) bad.push(what + '.' + name + ' is not enumerable');
    \\  check('get ' + what + '.' + name, d.get, 'get ' + name, 0);
    \\  if (writable) check('set ' + what + '.' + name, d.set, 'set ' + name, 1);
    \\  else if (d.set !== undefined) bad.push(what + '.' + name + ' has a setter');
    \\};
    \\const answer = () => bad.length ? bad.join('; ') : 'ok';
    \\
;

fn expectShapes(comptime checks: []const u8) !void {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "(() => {\n" ++ helpers ++ checks ++ "\nreturn answer();\n})()");
}

test "node650: a [Global] interface's members on the global are functions of WebIDL's shape" {
    try expectShapes(
        \\attribute('window', window, 'name', true);
        \\attribute('window', window, 'self', true);
        \\attribute('window', window, 'document', false);
        \\attribute('window', window, 'location', true);
        \\attribute('window', window, 'closed', false);
        \\operation('window', window, 'close', 0);
        \\operation('window', window, 'getComputedStyle', 1);
    );
}

test "node650: a namespace's and an interface object's members are functions of WebIDL's shape" {
    try expectShapes(
        \\operation('console', console, 'log', 0);
        \\operation('console', console, 'assert', 0);
        \\operation('CSS', CSS, 'escape', 1);
        \\operation('CSS', CSS, 'supports', 1);
        \\attribute('CSS', CSS, 'highlights', false);
        \\operation('AbortSignal', AbortSignal, 'abort', 0);
        \\operation('AbortSignal', AbortSignal, 'timeout', 1);
        \\operation('URL', URL, 'canParse', 1);
    );
}

test "node650: an iterable's, a setlike's and an iterator's members are functions of WebIDL's shape" {
    try expectShapes(
        \\for (const [name, length] of [['entries', 0], ['keys', 0], ['values', 0], ['forEach', 1]]) operation('Headers.prototype', Headers.prototype, name, length);
        \\if (Headers.prototype[Symbol.iterator] !== Headers.prototype.entries) bad.push('Headers @@iterator is not entries');
        \\attribute('Highlight.prototype', Highlight.prototype, 'size', false);
        \\operation('Highlight.prototype', Highlight.prototype, 'has', 1);
        \\if (Highlight.prototype[Symbol.iterator] !== Highlight.prototype.values) bad.push('Highlight @@iterator is not values');
        \\operation('ReadableStream.prototype', ReadableStream.prototype, 'values', 0);
        \\if (ReadableStream.prototype[Symbol.asyncIterator] !== ReadableStream.prototype.values) bad.push('ReadableStream @@asyncIterator is not values');
        \\if (Object.getOwnPropertyDescriptor(ReadableStream.prototype, Symbol.asyncIterator).enumerable) bad.push('ReadableStream @@asyncIterator is enumerable');
        \\operation('Headers iterator', Object.getPrototypeOf(new Headers().entries()), 'next', 0);
    );
}

test "node650: a legacy factory function is a constructor, with its interface's prototype" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm,
        \\(() => {
        \\  const d = Object.getOwnPropertyDescriptor(Image, 'prototype');
        \\  if (d.value !== HTMLImageElement.prototype || d.writable || d.enumerable || d.configurable) return 'prototype';
        \\  if (Image.name !== 'Image' || Image.length !== 0) return Image.name + ' ' + Image.length;
        \\  return new Image() instanceof HTMLImageElement ? 'ok' : 'not an image';
        \\})()
    );
}

test "node650: an attribute's functions on an interface prototype object are no constructors" {
    try expectShapes(
        \\attribute('Event.prototype', Event.prototype, 'type', false);
        \\attribute('Event.prototype', Event.prototype, 'returnValue', true);
        \\attribute('Node.prototype', Node.prototype, 'textContent', true);
        \\attribute('NodeList.prototype', NodeList.prototype, 'length', false);
        \\attribute('new Event', new Event('x'), 'isTrusted', false);
        \\operation('Node.prototype', Node.prototype, 'contains', 1);
    );
}

test "node650: an iterator prototype object inherits from the realm's %Iterator.prototype%, whatever script did to Array" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm,
        \\(() => {
        \\  const iterator_prototype = Object.getPrototypeOf(Object.getPrototypeOf([][Symbol.iterator]()));
        \\  const kept = Array.prototype.values;
        \\  let calls = 0;
        \\  Array.prototype.values = function () { calls++; return kept.call(this); };
        \\  const iterator = new Headers([['a', '1']]).entries();
        \\  Array.prototype.values = kept;
        \\  const prototype = Object.getPrototypeOf(iterator);
        \\  if (calls) return 'the binding called Array.prototype.values';
        \\  if (Object.getPrototypeOf(prototype) !== iterator_prototype) return 'another [[Prototype]]';
        \\  // WebIDL 3.7.9.2: `next` and the class string; @@iterator is inherited.
        \\  const own = Reflect.ownKeys(prototype).map(String).sort().join();
        \\  if (own !== 'Symbol(Symbol.toStringTag),next') return own;
        \\  return [...iterator].join() === 'a,1' ? 'ok' : 'not iterated';
        \\})()
    );
}
