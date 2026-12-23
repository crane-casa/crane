//! Lane evt657 batch 2 (GitHub #665, #657): a callback is invoked by one call
//! into V8 - "call a user object's operation" (WebIDL 3.11) and "invoke a
//! callback function" (3.12) steps 7-12 on locals in one C++ frame: the
//! callback read from its hold before any script runs, its realm entered,
//! the stored callback context made the backup incumbent, IsCallable or the
//! Get of the operation, Call - with clean up after running script and the
//! exception's report where they ran before. This file pins every guarantee
//! the one call must keep, at main first (they pass there), and counts that
//! the one call engaged where it must and not where it must not
//! (ReadPathCounts.callback_one_call_invokes, Debug builds').
//!
//! The floor ([ruling evt657-1] condition 4): once, passive, a listener
//! removed or added during dispatch, handleEvent objects, an exception
//! reported with dispatch going on and the microtask order around the report,
//! cross-realm listeners, and a listener whose callback nothing but the
//! running call keeps. A detached realm's callback is refused on the one call
//! as on the generic path (refusalOf: CallbackRealm.realmRunnable), pinned
//! where navigation detaches a realm (tests/v8/page_realm_operations_test.zig).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

fn oneCallInvokes(page: *fixture.Page) !u64 {
    return (try page.record()).read_path_counts.callback_one_call_invokes;
}

test "evt657 b2: a once listener is removed before its call: a dispatch from inside it does not reach it" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\const el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', () => { log.push('once'); el.dispatchEvent(new Event('ping')); }, { once: true });
        \\el.addEventListener('ping', () => log.push('second'));
        \\el.dispatchEvent(new Event('ping'));
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "once second second second");
}

test "evt657 b2: a passive listener's preventDefault cancels nothing; another listener's does" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('a', (e) => e.preventDefault(), { passive: true });
        \\el.addEventListener('b', (e) => e.preventDefault());
        \\const a = new Event('a', { cancelable: true });
        \\const b = new Event('b', { cancelable: true });
        \\[el.dispatchEvent(a), a.defaultPrevented, el.dispatchEvent(b), b.defaultPrevented].join(' ')
    , "true false false true");
}

test "evt657 b2: a listener removed during dispatch is not called; one added is called from the next dispatch" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\const el = document.body.appendChild(document.createElement('div'));
        \\const third = () => log.push('third');
        \\const second = () => log.push('second');
        \\el.addEventListener('ping', () => { log.push('first'); el.removeEventListener('ping', second); el.addEventListener('ping', third); });
        \\el.addEventListener('ping', second);
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('|');
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "first | first third");
}

test "evt657 b2: a handleEvent object's operation is got on every call, with the object as this; a callable object is called itself" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\let gets = 0;
        \\const el = document.body.appendChild(document.createElement('div'));
        \\const handler = { get handleEvent() { gets++; return function (e) { log.push('h:' + String(this === handler) + ':' + e.type); }; } };
        \\el.addEventListener('ping', handler);
        \\function callable(e) { log.push('f:' + String(this === el)); }
        \\callable.handleEvent = () => log.push('wrong');
        \\el.addEventListener('ping', callable);
        \\el.dispatchEvent(new Event('ping'));
        \\el.dispatchEvent(new Event('ping'));
        \\log.push('gets:' + gets);
        \\log.join(' ')
    , "h:true:ping f:true h:true:ping f:true gets:2");
}

test "evt657 b2: a listener the running call alone keeps is not collected mid-call" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\const el = document.body.appendChild(document.createElement('div'));
        \\let listener = function (e) {
        \\  el.removeEventListener('ping', listener);
        \\  listener = null;
        \\  // Nothing but this call keeps the function now.
        \\  TestUtils.gc();
        \\  const inner = { n: 1 };
        \\  TestUtils.gc();
        \\  log.push('after:' + inner.n + ':' + typeof arguments.callee);
        \\};
        \\el.addEventListener('ping', listener);
        \\el.dispatchEvent(new Event('ping'));
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "after:1:function");
}

test "evt657 b2: a listener of a same-origin frame's realm runs in that realm, its window.event the event, this the current target" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame,
        \\globalThis.seen = [];
        \\globalThis.frameListener = function (e) {
        \\  seen.push([this === e.currentTarget, window.event === e, e.type, Object.getPrototypeOf(seen) === Array.prototype].join(':'));
        \\};
        \\'ok'
    );
    const listener = try fixture.global(frame, "frameListener");
    defer ffi.v8_Global_Dispose(listener);
    try fixture.setGlobal(page.realm, "frameListener", listener);
    try fixture.ok(page.realm,
        \\const el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', frameListener);
        \\el.dispatchEvent(new Event('ping'));
        \\String(window.event) === 'undefined' ? 'ok' : 'page window.event ' + String(window.event)
    );
    try fixture.expect(frame, "seen.join(' ')", "true:true:ping:true");
}

test "evt657 b2: a listener's exception is reported after its call and its checkpoint; the dispatch goes on" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.log = [];
        \\window.addEventListener('error', (e) => { log.push('error:' + e.message); queueMicrotask(() => log.push('error-micro')); });
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', () => { queueMicrotask(() => log.push('micro')); log.push('first'); throw new Error('boom'); });
        \\el.addEventListener('ping', () => log.push('second'));
        \\globalThis.ping = new Event('ping');
        \\'ok'
    );
    // From native code, no script on the stack: each listener's clean up
    // checkpoints, and the report runs after the invocation is over
    // (docs/lessons/architecture-report-a-callbacks-exception-after-its-
    // invocation-is-over.md).
    try testing.expect(try fixture.fireFromNative(page.realm, "el", "ping"));
    try fixture.expect(page.realm, "log.join(' ')", "first micro error:Error: boom error-micro second");
}

test "evt657 b2: a handleEvent that is not callable is a TypeError reported, and the next listener runs" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const log = [];
        \\window.addEventListener('error', (e) => log.push('error:' + (e.error instanceof TypeError)));
        \\const el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', { handleEvent: 5 });
        \\el.addEventListener('ping', { get handleEvent() { throw new RangeError('getter'); } });
        \\el.addEventListener('ping', () => log.push('next'));
        \\el.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "error:true error:false next");
}

test "evt657 b2: a listener call, from script or from native code, and a queueMicrotask callback take the one call" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.n = 0;
        \\el.addEventListener('ping', () => { n++; });
        \\el.addEventListener('ping', { handleEvent() { n++; } });
        \\globalThis.ping = new Event('ping');
        \\'ok'
    );
    const Step = struct { source: []const u8, calls: u64 };
    const steps = [_]Step{
        // Ten listener calls: a function and a handleEvent object, five times.
        .{ .source = "for (let i = 0; i < 5; i++) el.dispatchEvent(new Event('ping')); 'ok'", .calls = 10 },
        // A microtask, run at the script's checkpoint.
        .{ .source = "queueMicrotask(() => { n++; }); 'ok'", .calls = 1 },
    };
    for (steps) |step| {
        const before = try oneCallInvokes(&page);
        try fixture.ok(page.realm, step.source);
        const made = try oneCallInvokes(&page) - before;
        testing.expectEqual(step.calls, made) catch |err| {
            std.debug.print("{s}: {d} one-call invokes\n", .{ step.source, made });
            return err;
        };
    }
    // The user agent's dispatch, from native code: two listener calls.
    const before = try oneCallInvokes(&page);
    try testing.expect(try fixture.fireFromNative(page.realm, "el", "ping"));
    try testing.expectEqual(before + 2, try oneCallInvokes(&page));
    // (A MutationObserver's delivery takes it too - v8_Callback_Call in the
    // branch stacks of observers.mutation-deliver - but a bare test realm has
    // no event loop to queue the delivery's microtask.)
    try fixture.expect(page.realm, "String(n)", "13");
}

test "evt657 b2: a callback whose return is converted, and an isolated world's listener, take the generic path" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    // A queuing strategy's size returns an unrestricted double: converted, so
    // generic. (A NodeFilter's unsigned short is read in the call:
    // evt657_r14_filter_call_test.zig.)
    try fixture.ok(page.realm, "globalThis.sizes = 0; new ReadableStream({ start(c) { globalThis.controller = c; } }, { size: () => ++sizes }); 'ok'");
    const before = try oneCallInvokes(&page);
    try fixture.expect(page.realm, "controller.enqueue('a'); String(sizes)", "1");
    try testing.expectEqual(before, try oneCallInvokes(&page));
    // A Browser that made an isolated world: its listeners convert in the
    // world the entered context names, so the generic path runs them.
    const world = try page.world(1);
    try fixture.ok(world, "globalThis.heard = 0; document.body.addEventListener('ping', () => { heard++; }); 'ok'");
    try fixture.ok(page.realm, "document.body.dispatchEvent(new Event('ping')); 'ok'");
    try fixture.expect(world, "String(heard)", "1");
    try testing.expectEqual(before, try oneCallInvokes(&page));
}
