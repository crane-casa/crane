//! Lane bind621 (GitHub #621): what the generic callback reads of a call without asking the C++ API - the platform
//! object `this` is, and an argument that is a platform object, null, undefined, a boolean or a small integer.
//!
//! The members that are no direct ones - `appendChild`, a setter, `addEventListener` - run the generic callback
//! (engines/v8 binding_plumbing.zig). It asked v8_wrapper.cpp for `this` and for each argument: 153 and 387 of the
//! instructions of `parent.appendChild(child)`. The same words are in the call's frame.
//!
//! The first test counts the asks (`receiver_api_reads`, `argument_api_reads`, a Debug build's counters): none for these
//! calls. The rest pin the answers, in every build: a value the frame does not answer for converts as it did, and what is
//! refused is refused with the same error.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.child = document.createElement('u');
    \\globalThis.controller = new AbortController();
    \\globalThis.signal = controller.signal;
    \\globalThis.target = new EventTarget();
    \\globalThis.listener = () => {};
    \\globalThis.range = document.createRange();
    \\globalThis.words = document.createTextNode('words');
    \\globalThis.input = document.createElement('input');
    \\globalThis.kids = el.childNodes;
    \\'ok'
;

/// One generic call each, none of which has anything to ask the C++ API.
const calls = [_][]const u8{
    // A node, in the receiver and in the argument.
    "if (el.appendChild(child) === child) k++;",
    "if (el.insertBefore(child, null) === child) k++;",
    "if (el.insertBefore(child, span) === child) k++;",
    "if (el.insertBefore(child, undefined) === child) k++;",
    // A setter: a boolean, an integer.
    "input.required = true; k++;",
    "input.required = false; k++;",
    "el.tabIndex = 3; k++;",
    "input.maxLength = 7; k++;",
    "if (words.substringData(0, 1) === 'w') k++;",
    // An object that is no node: a receiver, an argument, a node in another's argument.
    "range.setStart(words, 2); k++;",
    "range.selectNode(span); k++;",
    "if (range.comparePoint(span, 0) === 0) k++;",
    "if (range.compareBoundaryPoints(0, range) === 0) k++;",
};

/// Generic calls that pass a string. A string is read once and kept (string_caches.zig) until a collection, so these are
/// asked about their receiver alone.
const string_calls = [_][]const u8{
    "el.title = 'one'; k++;",
    "if (el.toggleAttribute('data-t', false) === false) k++;",
    // An EventTarget member's receiver is of either kind.
    "el.removeEventListener('go', listener); k++;",
    "signal.removeEventListener('go', listener); k++;",
    "target.removeEventListener('go', listener); k++;",
};

test "a generic call's receiver and arguments are read from its frame" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (calls) |body| {
        const receivers = try fixture.counter("receiver_api_reads");
        const arguments = try fixture.counter("argument_api_reads");
        errdefer std.debug.print("call: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(receivers, try fixture.counter("receiver_api_reads"));
        try testing.expectEqual(arguments, try fixture.counter("argument_api_reads"));
    }
}

test "the receiver of a call that passes a string is read from the frame, a node's and another object's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (string_calls) |body| {
        const receivers = try fixture.counter("receiver_api_reads");
        errdefer std.debug.print("call: {s}\n", .{body});
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(receivers, try fixture.counter("receiver_api_reads"));
    }
}

test "what is no platform object of the interface is refused as it was, and what converts converts" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\{ const wrong = [];
        \\const refused = (name, f) => { const said = throwsIn(TypeError, f); if (said) wrong.push(name + ': ' + said); };
        \\// An argument that is no node: an ordinary object whose first property is a number, a function, a proxy of a node, a
        \\// prototype, an heir of a node, another interface's object, a primitive, null where null is no node, a missing one.
        \\const strangers = { plain: { a: 64 }, fn: () => 1, proxied: new Proxy(child, {}), proto: Node.prototype, heir: Object.create(child),
        \\  signal, target, kids, number: 1, string: 's', symbol: Symbol('y'), big: 10n, yes: true, nothing: null, missing: undefined, window };
        \\for (const k in strangers) refused('appendChild ' + k, () => el.appendChild(strangers[k]));
        \\refused('appendChild ()', () => el.appendChild());
        \\for (const k in strangers) if (k !== 'nothing' && k !== 'missing') refused('insertBefore ' + k, () => el.insertBefore(child, strangers[k]));
        \\refused('insertBefore (child)', () => el.insertBefore(child));
        \\// A receiver that is none: the same objects, and a node of an interface the member is not of.
        \\for (const k in strangers) refused('receiver ' + k, () => Node.prototype.appendChild.call(strangers[k], child));
        \\refused('receiver of a setter', () => Object.getOwnPropertyDescriptor(Element.prototype, 'id').set.call(words, 'x'));
        \\refused('receiver of an operation', () => Element.prototype.toggleAttribute.call(words, 'x'));
        \\refused('a range as a node', () => el.appendChild(range));
        \\refused('a node as a range', () => range.compareBoundaryPoints(0, el));
        \\wrong.length === 0 ? 'ok' : wrong.join('; '); }
    );
    try fixture.expectOk(
        \\{ const wrong = [];
        \\const same = (name, got, want) => { if (!Object.is(got, want)) wrong.push(name + ': ' + String(got) + ' not ' + String(want)); };
        \\// ToBoolean of any value (WebIDL 3.2.3).
        \\for (const [value, want] of [[true, true], [false, false], [1, true], [0, false], [-0, false], [NaN, false], ['', false], ['0', true], [null, false],
        \\  [undefined, false], [{}, true], [Symbol('y'), true], [0n, false], [1n, true]]) { input.required = value; same('required = ' + String(value), input.required, want); }
        \\// ConvertToInt (3.2.4): a long is modulo 2^32, an unsigned one too.
        \\for (const [value, want] of [[3, 3], [-1, -1], [2147483647, 2147483647], [2147483648, -2147483648], [4294967301, 5], [1.9, 1], [-1.9, -1], [NaN, 0], [Infinity, 0],
        \\  ['7', 7], [null, 0], [undefined, 0], [true, 1], [{ valueOf() { return 9; } }, 9]]) { el.tabIndex = value; same('tabIndex = ' + String(value), el.tabIndex, want); }
        \\const refusedConversion = (f) => { try { f(); return 'nothing'; } catch (e) { return e.name; } };
        \\same('a symbol', refusedConversion(() => { el.tabIndex = Symbol('y'); }), 'TypeError');
        \\same('a bigint', refusedConversion(() => { el.tabIndex = 1n; }), 'TypeError');
        \\same('substringData(0, -1)', words.substringData(0, -1), 'words');
        \\same('substringData(-1, 1)', refusedConversion(() => words.substringData(-1, 1)), 'IndexSizeError');
        \\same('substringData(4294967296, 1)', words.substringData(4294967296, 1), 'w');
        \\same('maxLength', refusedConversion(() => { input.maxLength = -1; }), 'IndexSizeError');
        \\// An optional boolean: missing and undefined are not passed (3.2.21), null is false.
        \\same('toggle ()', el.toggleAttribute('data-o'), true);
        \\same('toggle undefined', el.toggleAttribute('data-o', undefined), false);
        \\same('toggle null', el.toggleAttribute('data-o', null), false);
        \\same('toggle true', el.toggleAttribute('data-o', true), true);
        \\same('toggle 0', el.toggleAttribute('data-o', 0), false);
        \\wrong.length === 0 ? 'ok' : wrong.join('; '); }
    );
}

test "the values are the call's own when the receiver, the arguments and optimized code mix" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // The same call sites with every kind of value in turn: what V8 keeps of the site says nothing of the value.
    try fixture.expectOk(
        \\const receivers = [el, span, document.createDocumentFragment(), text, {}, signal];
        \\const holds = [true, true, true, false, false, false];
        \\function put(o, c) { try { return Node.prototype.appendChild.call(o, c) === c; } catch (e) { return false; } }
        \\function need(o, v) { o.required = v; return o.required; }
        \\const values = [true, 0, false, 'x', null, 1.5], shown = [true, false, false, true, false, true];
        \\let bad = 0;
        \\for (let i = 0; i < 20000; i++) {
        \\  if (put(receivers[i % 6], child) !== holds[i % 6]) bad++;
        \\  if (need(input, values[i % 6]) !== shown[i % 6]) bad++;
        \\}
        \\bad === 0 ? 'ok' : 'bad ' + bad
    );
}

test "an isolated world's wrapper of a node is the node, as a receiver and as an argument" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_reads__", false);
    try Fixture.expectOkIn(world,
        \\const own = document.getElementById('a');
        \\const made = document.createElement('q');
        \\own.appendChild(made);
        \\own.title = 'from a world';
        \\own.tabIndex = 4;
        \\const said = [own.lastChild === made, own.title, own.tabIndex, own.removeChild(made) === made].join();
        \\said === 'true,from a world,4,true' ? 'ok' : said
    );
    try fixture.expectOk("el.title === 'from a world' && el.tabIndex === 4 ? 'ok' : el.title");
}
