//! `new X(...)` of any interface whose objects are no nodes: the object V8 made says its realm, so nothing is looked up again
//! to link it (GitHub #650; engines/v8 binding_plumbing.zig `constructPlainly`).
//!
//! The arguments are converted and the constructor's steps run as ever; what the binding did beside them is what goes: the
//! caller's context and the constructor's, the realm by its context's id, `this` by a strong handle, its prototype, its
//! record three times. The second object of an interface in a realm is linked in one entry into V8 (`plain_object_wraps`).
//!
//! What this file pins:
//! - it engages for every kind: no argument, a dictionary, a callback, a value kept for script;
//! - the arguments are read from the call: a handle is made for a value that is kept, and for no other;
//! - a dictionary's members are read and converted in the order WebIDL has, whatever they are;
//! - the object is a whole one: its prototype, its identity, what it keeps, across collections;
//! - a subclass, another realm's constructor and a call without `new` are what they were, and so is what throws;
//! - script that runs in the middle of a construction - a dictionary's getter - may collect, construct, wrap or take the
//!   constructor's frame away.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Of a hundred: a collection may be owed at one, and a realm's map may have moved in it.
const nearly_all = 95;

const kinds = [_][]const u8{
    "new EventTarget()",
    "new AbortController()",
    // (One of six numbers is numbers in the JavaScript object, with nothing to link: node650_matrices_test.zig.)
    "new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, i + 2, 0, 0, 0, 0, 1])",
    "new URL('http://a.test/b')",
    "new Headers({ a: 'b' })",
    "new Blob(['text'], { type: 'text/plain' })",
    "new CustomEvent('x', { detail: { n: i }, bubbles: true })",
    "new MouseEvent('click', { clientX: 4 })",
    "new MutationObserver(() => {})",
    "new ResizeObserver(() => {})",
    "new URLSearchParams('a=b')",
};

test "from a realm's second on, an object of any interface is linked in one entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (kinds) |made| {
        try fixture.expectOk("{ const i = 0; " ++ made ++ "; " ++ made ++ "; } 'ok'");
        const before = try fixture.counter("plain_object_wraps");
        try fixture.expectOk(comptime loopOf("if (" ++ made ++ ") k++;"));
        const linked = try fixture.counter("plain_object_wraps") - before;
        errdefer std.debug.print("{s}: {d} of 100 linked in one entry\n", .{ made, linked });
        try testing.expect(linked >= nearly_all);
    }
}

const given = [_]struct {
    make: []const u8,
    /// The handles one construction makes for what it is given.
    handles: i64,
}{
    .{ .make = "new EventTarget()", .handles = 0 },
    .{ .make = "new DOMRect(1, 2, 3, i)", .handles = 0 },
    .{ .make = "new Event('a-type-no-specification-names')", .handles = 0 },
    .{ .make = "new CustomEvent('x')", .handles = 0 },
    .{ .make = "new CustomEvent('x', { bubbles: true, cancelable: i > 3 })", .handles = 0 },
    .{ .make = "new MouseEvent('click', { clientX: i, ctrlKey: true })", .handles = 0 },
    // An `any` is the value itself. One that is plain data needs no handle, and an object is lent from the call: what the
    // event keeps of it is the collector's to find (runtime.TracedHold), no handle.
    .{ .make = "new CustomEvent('x', { detail: null })", .handles = 0 },
    .{ .make = "new CustomEvent('x', { detail: i })", .handles = 0 },
    .{ .make = "new CustomEvent('x', { detail: true })", .handles = 0 },
    .{ .make = "new CustomEvent('x', { detail: { n: i } })", .handles = 0 },
    // A getter's answer has the general conversion's.
    .{ .make = "new CustomEvent('x', { get detail() { return { n: i }; } })", .handles = 1 },
    // The function is the collector's to find from the object; nothing for the realm it came from.
    .{ .make = "new MutationObserver(() => {})", .handles = 0 },
};

/// The handles a page's script makes of its own accord.
fn handlesOf(fixture: *Fixture, source: []const u8) !i64 {
    const before = try fixture.counter("globals_created");
    try fixture.expectOk(source);
    return try fixture.counter("globals_created") - before;
}

test "what a constructor is given is read from the call: a handle is made for a value that is kept, and for no other" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const alone = try handlesOf(&fixture, comptime loopOf("k++;"));
    inline for (given) |case| {
        try fixture.expectOk("{ const i = 0; " ++ case.make ++ "; " ++ case.make ++ "; } 'ok'");
        const made = try handlesOf(&fixture, comptime loopOf("if (" ++ case.make ++ ") k++;")) - alone;
        errdefer std.debug.print("{s}: {d} handles for 100\n", .{ case.make, made });
        // A collection may come in the middle, and its finalizers make a few.
        try testing.expect(made <= case.handles * 100 + 30);
        if (case.handles != 0) try testing.expect(made >= case.handles * 100);
    }
}

test "a dictionary's members are read and converted one after another, an any as the value it is" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [], order = [], kept = {};
        \\const named = (name, value) => ({ enumerable: true, get() { order.push('get ' + name); return value; } });
        \\const said = (name, how, value) => ({ [how]() { order.push(name); return value; } });
        \\const init = Object.defineProperties({}, {
        \\  bubbles: named('bubbles', 1), cancelable: named('cancelable', ''), composed: named('composed', undefined), colno: named('colno', said('colno', 'valueOf', 3)),
        \\  error: named('error', kept), filename: named('filename', said('filename', 'toString', 'f')), lineno: named('lineno', '4'), message: named('message', said('message', 'toString', 'm')),
        \\});
        \\for (let i = 0; i < 3; i++) {
        \\  order.length = 0;
        \\  const e = new ErrorEvent('x', init);
        \\  if (order.join() !== 'get bubbles,get cancelable,get composed,get colno,colno,get error,get filename,filename,get lineno,get message,message') bad.push(order.join());
        \\  if (!e.bubbles || e.cancelable || e.composed || e.colno !== 3 || e.error !== kept || e.filename !== 'f' || e.lineno !== 4 || e.message !== 'm') bad.push('values ' + i);
        \\}
        \\// A member that throws ends the conversion with those before it converted: a handle of one is let go.
        \\for (let i = 0; i < 3; i++) {
        \\  try { new ErrorEvent('x', { error: { i }, get filename() { throw kept; } }); bad.push('no throw'); } catch (e) { if (e !== kept) bad.push('threw ' + e); }
        \\}
        \\const symbol = Symbol('s'), fn = () => {}, values = [null, true, false, 0, -0, 1.5, NaN, Infinity, 2 ** 53, 5n, 2n ** 70n, '', 'text', 'x'.repeat(5000), '\u{1F600}\uD800', symbol, fn, kept, [1], new Date(0)];
        \\for (const value of values) {
        \\  const e = new CustomEvent('x', { detail: value });
        \\  if (!Object.is(e.detail, value)) bad.push('detail ' + String(value).slice(0, 20) + ' came back ' + String(e.detail).slice(0, 20));
        \\}
        \\if (new CustomEvent('x', { detail: undefined }).detail !== null || new CustomEvent('x', {}).detail !== null || new CustomEvent('x', null).detail !== null || new CustomEvent('x').detail !== null) bad.push('no detail');
        \\bad.length ? bad.join('; ') : 'ok'
    );
}

test "the objects are whole: their prototype, their identity and what they keep, across collections" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.kept = [];
        \\globalThis.bad = [];
        \\for (let round = 0; round < 40; round++) {
        \\  const detail = { round }, heard = [], signal = new AbortController();
        \\  const event = new CustomEvent('ping', { detail }), target = new EventTarget(), rect = new DOMRect(round, 1, 2, 3), url = new URL('http://a.test/' + round);
        \\  const observer = new MutationObserver((records) => { globalThis.delivered = (globalThis.delivered ?? 0) + records.length; });
        \\  for (const [object, Type] of [[event, CustomEvent], [target, EventTarget], [rect, DOMRect], [url, URL], [observer, MutationObserver], [signal, AbortController]])
        \\    if (Object.getPrototypeOf(object) !== Type.prototype || object.constructor !== Type || !(object instanceof Type)) bad.push(Type.name + ' ' + round);
        \\  target.addEventListener('ping', (e) => heard.push(e));
        \\  target.dispatchEvent(event);
        \\  if (heard[0] !== event || event.target !== target || event.detail !== detail) bad.push('event ' + round);
        \\  observer.observe(el, { attributes: true });
        \\  kept.push(Object.assign(event, { round }), rect, url, observer);
        \\}
        \\bad.length ? bad.join('; ') : 'ok'
    );
    try fixture.collect();
    try fixture.expectOk(
        \\for (let at = 0; at < kept.length; at += 4) {
        \\  const [event, rect, url] = kept.slice(at, at + 3), round = at / 4;
        \\  if (event.round !== round || event.detail.round !== round || event.type !== 'ping') bad.push('kept event ' + round);
        \\  if (rect.x !== round || url.href !== 'http://a.test/' + round) bad.push('kept rect or url ' + round);
        \\}
        \\bad.length ? bad.join('; ') : 'ok'
    );
}

test "a subclass, another realm's constructor, a call without new and what throws are what they were" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [], check = (what, ok) => { if (!ok) bad.push(what); };
        \\const throws = (what, Type, make) => { try { make(); bad.push(what + ' did not throw'); } catch (e) { if (!(e instanceof Type)) bad.push(what + ' threw ' + e); } };
        \\class Mine extends EventTarget { constructor() { super(); this.mine = true; } }
        \\const frame = document.body.appendChild(document.createElement('iframe')), theirs = frame.contentWindow;
        \\for (let i = 0; i < 5; i++) {
        \\  new EventTarget(); new theirs.EventTarget(); new CustomEvent('x', {}); new URL('http://a.test/');
        \\  const mine = new Mine(), foreign = new theirs.EventTarget(), reflected = Reflect.construct(EventTarget, [], theirs.EventTarget);
        \\  check('subclass', mine.mine && Object.getPrototypeOf(mine) === Mine.prototype && mine.dispatchEvent(new Event('x')));
        \\  check('their realm', Object.getPrototypeOf(foreign) === theirs.EventTarget.prototype);
        \\  check('another NewTarget', Object.getPrototypeOf(reflected) === theirs.EventTarget.prototype);
        \\  throws('no new', TypeError, () => EventTarget());
        \\  throws('no new on one', TypeError, () => EventTarget.call(new EventTarget()));
        \\  throws('a missing argument', TypeError, () => new CustomEvent());
        \\  throws('a wrong argument', TypeError, () => new URL('no url'));
        \\  throws('a wrong dictionary', TypeError, () => new CustomEvent('x', 5));
        \\  throws('a callback that is none', TypeError, () => new MutationObserver({}));
        \\  throws('a getter', RangeError, () => new CustomEvent('x', { get detail() { throw new RangeError('own'); } }));
        \\  throws('a toString', RangeError, () => new CustomEvent({ toString() { throw new RangeError('own'); } }));
        \\}
        \\bad.length ? bad.join('; ') : 'ok'
    );
}

test "script in the middle of a construction may construct, collect, or take the constructor's frame away" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [], check = (what, ok) => { if (!ok) bad.push(what); };
        \\globalThis.frames6 = Array.from({ length: 6 }, () => document.body.appendChild(document.createElement('iframe')));
        \\for (let i = 0; i < 3; i++) new CustomEvent('x', { detail: i });
        \\// Another of its interface, and a good many objects, while one is made.
        \\for (let i = 0; i < 20; i++) {
        \\  let inner;
        \\  const outer = new CustomEvent('outer', { get detail() { inner = new CustomEvent('inner', { detail: i }); for (let n = 0; n < 3000; n++) new DOMRect(n, 0, 1, 1); return { i }; } });
        \\  check('outer ' + i, outer.type === 'outer' && outer.detail.i === i && inner.type === 'inner' && inner.detail === i && outer !== inner);
        \\}
        \\// The constructor's frame goes: the object is made, in the realm that made it.
        \\for (const frame of frames6) {
        \\  const Theirs = frame.contentWindow.CustomEvent, proto = Theirs.prototype;
        \\  new Theirs('x', { detail: 1 }); new Theirs('x', { detail: 2 });
        \\  const event = new Theirs('gone', { get detail() { frame.remove(); return { kept: true }; } });
        \\  check('its frame gone', event.type === 'gone' && event.detail.kept && Object.getPrototypeOf(event) === proto);
        \\  const after = new Theirs('after', { detail: 3 });
        \\  check('after that', after.detail === 3 && Object.getPrototypeOf(after) === proto);
        \\}
        \\bad.length ? bad.join('; ') : 'ok'
    );
    try fixture.collect();
    try fixture.expectOk("new CustomEvent('x', { detail: 'last' }).detail === 'last' ? 'ok' : 'lost'");
}
