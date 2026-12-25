//! Lane evt657 round 16 (GitHub #928): an exception that the browser makes.
//!
//! A failed DOM call, a rejected request and `controller.abort()` make a
//! DOMException. It was made by a call of the realm's own constructor from the
//! engine's adapter: its message and its name into two strings, the generic
//! constructor callback, and the strings read back, for an object nobody but
//! the browser had a hand in. It is made as any object of the browser's is
//! now, and keeps what script can tell of it: its realm's prototype, its name,
//! message and code, and the `stack` of where it was made.
//!
//! The first test counts; the others hold what a page reads. The stack is
//! read as it was: a DOMException has one if an Error has
//! (webidl/ecmascript-binding/es-exceptions/DOMException-custom-bindings.any.js),
//! and a QuotaExceededError, which had none when the browser made it, too.

const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

const page_start =
    \\globalThis.controllers = Array.from({ length: 200 }, () => new AbortController());
    \\globalThis.signals = controllers.map((c) => c.signal);
    \\/// What a page reads of an exception.
    \\globalThis.told = (e) => [e.name, e.code, e.message.length > 0, Object.getOwnPropertyNames(e).join(), e instanceof DOMException, e instanceof Error, Object.prototype.toString.call(e), String(e) === e.name + ': ' + e.message, e.stack.split('\n')[0] === String(e), e.stack.includes('at ')].join(' ');
    \\globalThis.thrown = (call) => { try { call(); return 'nothing'; } catch (e) { return e; } };
    \\'ok'
;

test "evt657 r16: an exception that the browser makes runs no constructor of the page's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const before = try fixture.bindingEntries();
    try fixture.expectOk(comptime loopOf("controllers[i].abort(); if (signals[i].aborted) k++;"));
    // The one call of each.
    try testing.expectEqual(before + 100, try fixture.bindingEntries());
    try fixture.expectOk("told(signals[7].reason) === 'AbortError 20 true stack true true [object DOMException] true true true' ? 'ok' : told(signals[7].reason)");
}

/// What makes an exception, and what it is.
const made = [_]struct { []const u8, []const u8 }{
    .{ "document.createElement('')", "InvalidCharacterError 5 true stack true true [object DOMException] true true true" },
    .{ "document.querySelector('!')", "SyntaxError 12 true stack true true [object DOMException] true true true" },
    .{ "document.body.append(document.documentElement)", "HierarchyRequestError 3 true stack true true [object DOMException] true true true" },
    .{ "document.body.removeChild(document.head)", "NotFoundError 8 true stack true true [object DOMException] true true true" },
    .{ "structuredClone(() => {})", "DataCloneError 25 true stack true true [object DOMException] true true true" },
    .{ "document.createEvent('Event').initEvent && new EventTarget().dispatchEvent(document.createEvent('Event'))", "InvalidStateError 11 true stack true true [object DOMException] true true true" },
    .{ "crypto.getRandomValues(new Uint8Array(65537))", "QuotaExceededError 22 true stack true true [object QuotaExceededError] true true true" },
    // (A script's own has no property of its own: its `stack` is Error.prototype's, node650_exception_stack_test.zig.)
    .{ "(() => { throw new DOMException('mine', 'AbortError'); })()", "AbortError 20 true  true true [object DOMException] true true true" },
    .{ "(() => { throw new DOMException('mine', 'A name of a page'); })()", "A name of a page 0 true  true true [object DOMException] true true true" },
    .{ "AbortSignal.abort().throwIfAborted()", "AbortError 20 true stack true true [object DOMException] true true true" },
};

test "evt657 r16: a page reads of an exception what it read before, whoever makes it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (made) |case| {
        fixture.expectOk("(() => { const e = thrown(() => " ++ case[0] ++ "), got = typeof e === 'string' ? e : told(e); return got === " ++ std.fmt.comptimePrint("'{s}'", .{case[1]}) ++ " ? 'ok' : got; })()") catch |err| {
            std.debug.print("{t}: {s}\n", .{ err, case[0] });
            failed = true;
        };
    }
    try testing.expect(!failed);
}

test "evt657 r16: an exception's stack begins where the page called, and stops at the limit it set" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\function inner() { document.createElement(''); }
        \\function outer() { inner(); }
        \\globalThis.lines = (e) => e.stack.split('\n').slice(1).map((line) => /at (\w+)/.exec(line)?.[1]).slice(0, 2).join();
        \\const aborted = (function stop() { const c = controllers[150]; c.abort(); return c.signal.reason; })();
        \\const both = lines(thrown(outer)) + ' ' + lines(aborted).split(',')[0];
        \\Error.stackTraceLimit = 1; const one = thrown(outer).stack.split('\n').length;
        \\Error.stackTraceLimit = 10;
        \\both === 'inner,outer stop' && one === 2 ? 'ok' : both + ' ' + one
    );
}

test "evt657 r16: an exception is of the realm whose object threw it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\const inside = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\const theirs = thrown(() => inside.document.createElement('')), ours = thrown(() => document.createElement(''));
        \\const controller = new inside.AbortController(); controller.abort();
        \\const reason = controller.signal.reason;
        \\[theirs instanceof inside.DOMException, theirs instanceof DOMException, ours instanceof DOMException, ours instanceof inside.DOMException, reason instanceof inside.DOMException, Object.getPrototypeOf(reason) === inside.DOMException.prototype].join() === 'true,false,true,false,true,true' ? 'ok' : 'another realm'
    );
}

test "evt657 r16: what a page did to the constructor or its prototype changes nothing of an exception's making" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk(
        \\const real = DOMException, proto = DOMException.prototype; let ran = 0;
        \\globalThis.DOMException = function () { ran++; };
        \\Object.defineProperty(proto, 'mine', { value: 1 });
        \\const e = thrown(() => document.createElement(''));
        \\globalThis.DOMException = real;
        \\ran === 0 && e.mine === 1 && Object.getPrototypeOf(e) === proto && e.constructor === real ? 'ok' : 'not as it was'
    );
}

test "evt657 r16: exceptions come and go with their names and messages" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    for (0..3) |_| {
        try fixture.expectOk(
            \\globalThis.kept = [];
            \\for (let i = 0; i < 300; i++) {
            \\  const e = [() => document.createElement(''), () => { throw new DOMException('m'.repeat(i), 'n' + i); }, () => crypto.getRandomValues(new Uint8Array(65537))].map(thrown);
            \\  if (i % 50 === 0) kept.push(...e, structuredClone(e[1]));
            \\}
            \\'ok'
        );
        try fixture.collect();
        try fixture.expectOk("kept.map((e) => e.name).join() === Array.from({ length: 6 }, (_, i) => ['InvalidCharacterError', 'n' + i * 50, 'QuotaExceededError', 'n' + i * 50]).flat().join() && kept[5].message.length === 50 ? 'ok' : kept.map((e) => e.name).join()");
    }
}
