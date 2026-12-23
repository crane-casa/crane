//! Lane bind621 (GitHub #621, #843): the members of an options object are read by V8's own code once a type of them is read
//! often (v8_wrapper.cpp "DICTIONARY READERS"), and script cannot tell.
//!
//! WebIDL 3.2.18 asks the object for every member its type has: 30 for `new MouseEvent('click', { bubbles: true })`, which were 30
//! searches of the object and its prototype chain, two thirds of the call. A function of V8's own reads them with its inline caches.
//!
//! What each test compares is one call before the type has its reader with the same call hundreds of times over, by when it has: a
//! reader is made once some 4,000 members were read that no object gave, 140 mouse events. Compared are the reads in their order
//! with what runs between them, the results, the errors with their stacks, and what a getter finds of who called it.
const std = @import("std");
const Fixture = @import("bind621_page.zig").Fixture;

/// `watched(object)`: every question of the object, and every conversion of one of its values, is noted in `log`.
const setup =
    \\globalThis.log = [];
    \\globalThis.watched = (object) => new Proxy(object, {
    \\  get(target, key, receiver) { log.push('get ' + String(key)); return Reflect.get(target, key, receiver); },
    \\  has(target, key) { log.push('has ' + String(key)); return Reflect.has(target, key); },
    \\  getOwnPropertyDescriptor(target, key) { log.push('own ' + String(key)); return Reflect.getOwnPropertyDescriptor(target, key); },
    \\});
    \\globalThis.noisy = (name, value) => ({ [Symbol.toPrimitive](hint) { log.push(name + ' to ' + hint); return value; } });
    \\// What `make` does, thrown or answered, with everything it asked on the way.
    \\globalThis.tell = (make, read) => {
    \\  log = []; let said;
    \\  try { const made = make(); said = read(made); } catch (why) { said = why instanceof Error ? why.name + ': ' + why.message : 'thrown ' + String(why); }
    \\  return JSON.stringify([log, said]);
    \\};
    \\// The first answer, before the type has a reader, against sixty later ones. (Every one of them is of a Proxy, or has one of
    \\// its members from one: a reader leaves those to be asked as ever.)
    \\globalThis.steady = (name, make, read) => {
    \\  const first = tell(make, read);
    \\  if (JSON.parse(first)[0].length === 0) return name + ': nothing was asked';
    \\  for (let i = 0; i < 60; i++) { const now = tell(make, read); if (now !== first) return name + ' in round ' + i + '\n' + first + '\n' + now; }
    \\  return '';
    \\};
    \\'ok'
;

test "an options object is asked the same, in the same order, however often its type is read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\(() => {
        \\  const text = (event) => [event.bubbles, event.detail, event.screenX, event.clientX, event.clientY, event.button, event.ctrlKey, event.relatedTarget === el, event.view === window];
        \\  const key = (event) => [event.key, event.code, event.location, event.repeat, event.shiftKey, event.composed];
        \\  const cases = [
        \\    ['a mouse event', () => new MouseEvent('x', watched({ bubbles: {}, detail: noisy('detail', '7'), screenX: noisy('screenX', 3), clientX: '4', clientY: null, button: undefined, ctrlKey: 'yes', relatedTarget: el, view: window })), text],
        \\    ['a mouse event with a bad number', () => new MouseEvent('x', watched({ detail: 1, screenX: Symbol('s'), view: window })), text],
        \\    ['a mouse event with a bad object', () => new MouseEvent('x', watched({ button: 1, relatedTarget: {}, view: window })), text],
        \\    ['a key', () => new KeyboardEvent('x', watched({ key: noisy('key', 'a'), code: 5, location: noisy('location', 2), repeat: 1, shiftKey: NaN, composed: true })), key],
        \\    ['a custom event', () => new CustomEvent('x', watched({ detail: 5, bubbles: 1 })), (e) => [e.detail, e.bubbles, e.cancelable]],
        \\    ['an observer', () => { const o = new MutationObserver(() => {}); o.observe(el, watched({ childList: 0, attributes: noisy('attributes', 1), attributeFilter: ['a', noisy('filter', 'b')], subtree: 1 })); return o; }, (o) => o.takeRecords().length],
        \\    ['an observer that throws', () => new MutationObserver(() => {}).observe(el, watched({ characterDataOldValue: true, characterData: false })), String],
        \\    ['a thrown value', () => new MouseEvent('x', watched({ get bubbles() { log.push('bubbles'); return true; }, get button() { throw 'mine'; }, get view() { log.push('view'); return window; } })), text],
        \\    ['a listener', () => { const f = () => {}; doc.createElement('p').addEventListener('x', f, watched({ once: 1, passive: 0, signal: undefined })); }, String],
        \\    ['a shadow root', () => doc.createElement('p').attachShadow(watched({ mode: noisy('mode', 'open'), delegatesFocus: 1 })), (root) => [root.mode, root.delegatesFocus]],
        \\    ['a shadow root with no mode', () => doc.createElement('p').attachShadow(watched({ delegatesFocus: 1 })), String],
        \\    ['a request', () => new Request('http://a.test/', watched({ method: noisy('method', 'POST'), body: 'b', headers: [['x', noisy('header', 'y')]], keepalive: noisy('keepalive', 1) })), (r) => [r.method, r.headers.get('x'), r.keepalive]],
        \\  ];
        \\  return cases.map((one) => steady(...one)).filter(Boolean).join('\n\n') || 'ok';
        \\})()
    );
}

test "a getter of an options object finds who called it as before, and its errors tell the same stack" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\(() => {
        \\  let stack; const seen = [];
        \\  const options = { get bubbles() { stack = new Error('here').stack; return true; }, get button() { return missing.nowhere; } };
        \\  function makes() { try { new MouseEvent('x', options); } catch (why) { return [stack, why.name, why.message, why.stack].join('\n--\n'); } return 'nothing thrown'; }
        \\  for (let i = 0; i < 400; i++) seen.push(makes());
        \\  if (!seen[0].includes('makes') || !seen[0].includes('ReferenceError')) return 'no stack: ' + seen[0];
        \\  for (const [i, one] of seen.entries()) if (one !== seen[0]) return 'call ' + i + ':\n' + one + '\nis not\n' + seen[0];
        \\  // V8's own list of the frames.
        \\  const was = Error.prepareStackTrace, frames = [];
        \\  Error.prepareStackTrace = (error, sites) => sites.map((site) => site.getFunctionName() + ':' + site.getThis()).join(' < ');
        \\  const names = { get bubbles() { frames.push(new Error().stack); return true; } };
        \\  for (let i = 0; i < 400; i++) new KeyboardEvent('x', names);
        \\  Error.prepareStackTrace = was;
        \\  return frames.length === 400 && frames.every((one) => one === frames[0]) ? 'ok' : frames.slice(0, 3).join('\n');
        \\})()
    );
}

test "a getter may read its own type, and change the page's prototypes, while an options object is read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  let depth = 0;
        \\  const nested = { get bubbles() { return depth++ < 3 ? new MouseEvent('y', nested).bubbles : true; }, get cancelable() { return true; }, screenX: 9 };
        \\  for (let i = 0; i < 300; i++) { depth = 0; const e = new MouseEvent('x', nested); if (!e.bubbles || !e.cancelable || e.screenX !== 9) return 'a nested read'; }
        \\  // What a page puts on Object.prototype every options object has, and what it does to its Arrays no reader sees.
        \\  const push = Array.prototype.push, iterate = Array.prototype[Symbol.iterator];
        \\  try {
        \\    Object.prototype.cancelable = true; Object.defineProperty(Object.prototype, 'detail', { get() { return this.mine ?? 4; }, configurable: true });
        \\    Array.prototype.push = () => { throw new Error('the page\'s push'); };
        \\    Object.defineProperty(Array.prototype, 0, { set() { throw new Error('the page\'s setter'); }, configurable: true });
        \\    for (let i = 0; i < 300; i++) { const e = new MouseEvent('x', { mine: i }), f = new MouseEvent('x', {}); if (!e.cancelable || e.detail !== i || f.detail !== 4 || e.bubbles) return 'the prototype\'s members: ' + e.detail; }
        \\  } finally { delete Object.prototype.cancelable; delete Object.prototype.detail; Array.prototype.push = push; delete Array.prototype[0]; }
        \\  // Objects of every shape: one with the member, without it, with it on a prototype, with an exotic one, a function, an array.
        \\  class Options { get bubbles() { return true; } }
        \\  const shapes = [{}, { bubbles: 1 }, new Options(), Object.create({ bubbles: true }), Object.create(null), Object.assign(() => {}, { bubbles: 1 }), Object.assign([], { bubbles: 1 }), new Proxy({ bubbles: 1 }, {}), new Map(), window];
        \\  const want = [false, true, true, true, false, true, true, true, false, false];
        \\  for (let i = 0; i < 200; i++) if (new MouseEvent('x', shapes[i % 10]).bubbles !== want[i % 10]) return 'shape ' + i % 10;
        \\  return 'ok';
        \\})()
    );
}

test "the errors of an options object are the realm's whose function was called, also when the frame is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), inner = frame.contentWindow, Theirs = inner.MouseEvent, TheirError = inner.TypeError;
        \\  const wrong = (make, error) => { try { make(); } catch (why) { return !(why instanceof error); } return true; };
        \\  for (let i = 0; i < 300; i++) {
        \\    if (wrong(() => new Theirs('x', { screenX: 1n }), TheirError) || wrong(() => new MouseEvent('x', { screenX: 1n }), TypeError)) return 'an error of the wrong realm';
        \\    if (!(new Theirs('x', { bubbles: true }).bubbles)) return 'the frame\'s event';
        \\  }
        \\  frame.remove();
        \\  for (let i = 0; i < 300; i++) if (new MouseEvent('x', { screenX: i }).screenX !== i) return 'after the frame';
        \\  return 'ok';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("(() => { for (let i = 0; i < 300; i++) if (new MouseEvent('x', { clientX: i, bubbles: true }).clientX !== i) return 'after a collection'; return 'ok'; })()");
}
