//! What it takes to set a stream up (lane str652, GitHub #652): Streams 4.2.4
//! `new ReadableStream(underlyingSource, strategy)` and its two like it, from
//! the binding's arguments to the end of start().
//!
//! - The functions script's object had, and the object, are the controller's:
//!   kept in its own State, not in a block beside it (js.AlgorithmValues).
//! - A new stream's wrapper is the object of the constructor's call, which
//!   keeps it, and it its controller: the setup holds neither.
//! - The two edges between a stream and its controller, or its reader, are
//!   drawn with no strong handle on either.
//! - start() returns `any`, and so do most event handlers: what a call returns
//!   needs no conversion then, and the one call into the engine makes it
//!   (protocol_callbacks.invokeDirect).
//!
//! The first three tests count that; the others pin what a callback's value
//! does, whichever way it was called.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const protocol = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const rounds_lib = @import("handle_rounds.zig");
const collect = @import("collect_now.zig");
const fixture = @import("evt657_page.zig");
const Counting = @import("counting_allocator.zig").Counting;

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

const shapes = [_]struct { name: []const u8, one: []const u8 }{
    .{ .name = "a readable stream", .one = "new ReadableStream({ start(c) { c.close(); } })" },
    .{ .name = "a readable stream with every member", .one = "new ReadableStream({ start(c) { c.close(); }, pull() {}, cancel() {} }, { highWaterMark: 1, size() { return 1; } })" },
    .{ .name = "a byte stream", .one = "new ReadableStream({ type: 'bytes', start(c) { c.close(); }, pull() {}, cancel() {} })" },
    .{ .name = "a readable stream with its reader", .one = "new ReadableStream({ start(c) { c.close(); } }).getReader()" },
};

test "a stream keeps the functions script gave it with no block of their own" {
    var counting: Counting = .{};
    var page: rounds_lib.Page = undefined;
    try page.startWith("https://str652-setup-blocks.test", counting.allocator());
    defer page.end();
    var wrong = false;
    for (shapes) |shape| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 1000; i++) {s}; 'ok'", .{shape.one});
        defer testing.allocator.free(source);
        // The first round makes the realm's interface objects and grows its tables.
        for (0..2) |_| {
            try rounds_lib.expectEval(page.realm, source, "ok");
            try turns(&page);
        }
        const before = counting.blocks;
        try rounds_lib.expectEval(page.realm, source, "ok");
        const made = counting.blocks - before;
        if (made < 500) continue;
        wrong = true;
        std.debug.print("{s}: {d} blocks for 1000\n", .{ shape.name, made });
    }
    if (wrong) return error.TooManyBlocks;
}

/// The wrappers the agent's caches held strongly when script last called
/// `strongNow()`.
var strong: u64 = 0;

fn strongNow(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    strong = ffi.v8_test_WrapperCells_Strong(info.getIsolate(), null);
}

test "the setup of a stream holds neither the stream nor its controller: the constructor's call keeps them" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-setup-holds.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    try collect.installFunction(&page, "strongNow", strongNow);
    for ([_][]const u8{
        "new ReadableStream({ start(c) { strongNow(); collectNow(); globalThis.kept = c; }, pull() {} }); 'ok'",
        "new ReadableStream({ type: 'bytes', start(c) { strongNow(); collectNow(); globalThis.kept = c; } }); 'ok'",
        "new WritableStream({ start(c) { strongNow(); collectNow(); globalThis.kept = c; } }); 'ok'",
    }) |source| {
        try rounds_lib.expectEval(page.realm, "strongNow(); 'ok'", "ok");
        const before = strong;
        try rounds_lib.expectEval(page.realm, source, "ok");
        const during = strong;
        try turns(&page);
        // The controller and, by its edge, the stream outlived the collection inside start().
        try rounds_lib.expectEval(page.realm, "kept.error(1); collectNow(); kept.error(2); 'ok'", "ok");
        testing.expectEqual(before, during) catch |err| {
            std.debug.print("in {s}\n", .{source});
            return err;
        };
    }
}

fn oneCalls(page: *fixture.Page) !u64 {
    return (try page.record()).read_path_counts.callback_one_call_invokes;
}

test "start() and an event handler are called by the one call into the engine" {
    if (builtin.mode != .debug) return error.SkipZigTest; // the counter is Debug's
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.el = document.body.appendChild(document.createElement('div')); globalThis.n = 0; 'ok'");
    var wrong = false;
    for ([_][]const u8{
        "new ReadableStream({ start(c) { n++; c.close(); } }); 'ok'",
        "new ReadableStream({ type: 'bytes', start(c) { n++; c.close(); } }); 'ok'",
        "new WritableStream({ start(c) { n++; return 5; } }); 'ok'",
        "new TransformStream({ start(c) { n++; return {}; } }); 'ok'",
        "try { new ReadableStream({ start() { n++; throw 1; } }); } catch {} 'ok'",
        "el.onclick = () => { n++; }; el.dispatchEvent(new Event('click')); 'ok'",
    }) |source| {
        try fixture.ok(page.realm, "n = 0; 'ok'");
        const before = try oneCalls(&page);
        try fixture.ok(page.realm, source);
        const made = try oneCalls(&page) - before;
        try fixture.expect(page.realm, "String(n)", "1");
        if (made == 1) continue;
        wrong = true;
        std.debug.print("{s}: {d} one-call invokes\n", .{ source, made });
    }
    if (wrong) return error.CalledTheLongWay;
}

test "what start() returns, or throws, does what it does" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-setup-start.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    // Each kind of stream: a value, an object, a promise, a thenable, a rejection; pull(), write() and transform() wait for it.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = [];
        \\const read = (name, returned) => kept.push(new ReadableStream({ start() { collectNow(); return returned; }, pull(c) { log.push(name + ' pull'); c.close(); } }));
        \\const write = (name, returned) => { const w = new WritableStream({ start() { collectNow(); return returned; }, write(x) { log.push(name + ' ' + x); } }).getWriter(); kept.push(w); w.write('write').catch((e) => log.push(name + ' refused ' + e)); w.closed.catch(() => {}); };
        \\const turn = (name, returned) => { const t = new TransformStream({ start() { collectNow(); return returned; }, transform(x) { log.push(name + ' ' + x); } }, undefined, { highWaterMark: 1 }); kept.push(t); t.writable.getWriter().write('transform').catch((e) => log.push(name + ' refused ' + e)); };
        \\for (const make of [read, write, turn]) {
        \\  make('undefined', undefined); make('null', null); make('number', 7); make('string', 'text'); make('object', {}); make('function', () => 1);
        \\  make('promise', Promise.resolve(1)); make('thenable', { then(f) { f(); } }); make('rejected', Promise.reject('no')); make('forever', new Promise(() => {}));
        \\}
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.filter((l) => l.endsWith('pull')).map((l) => l.split(' ')[0]).sort().join(' ')", "function null number object promise string thenable undefined");
    try rounds_lib.expectEval(page.realm, "log.filter((l) => l.endsWith(' write')).map((l) => l.split(' ')[0]).sort().join(' ')", "function null number object promise string thenable undefined");
    try rounds_lib.expectEval(page.realm, "log.filter((l) => l.endsWith(' transform')).map((l) => l.split(' ')[0]).sort().join(' ')", "function null number object promise string thenable undefined");
    try rounds_lib.expectEval(page.realm, "log.filter((l) => l.includes('refused')).sort().join(', ')", "rejected refused no, rejected refused no");
    // A throw is the constructor's, with the value as it was thrown; the controller script kept goes on with the strategy's size().
    try rounds_lib.expectEval(page.realm,
        \\log.length = 0;
        \\const thrown = { a: 1 };
        \\for (const [make, member] of [[ReadableStream, 'pull'], [WritableStream, 'write'], [TransformStream, 'transform']]) {
        \\  let c;
        \\  const made = { start(k) { c = k; collectNow(); throw thrown; }, [member]() { log.push('never'); } };
        \\  try { new make(made, { size(x) { log.push('size ' + x); return 2; } }); log.push('made'); } catch (e) { log.push(make.name + ' ' + (e === thrown)); }
        \\  collectNow(); collectNow();
        \\  if (make === ReadableStream) { c.enqueue('a'); log.push(c.desiredSize); collectNow(); c.close(); }
        \\  if (make === WritableStream) { log.push(c.signal.aborted); c.error(1); }
        \\  if (make === TransformStream) { log.push(c.desiredSize); c.enqueue('b'); c.terminate(); }
        \\}
        \\log.join(', ')
    , "ReadableStream true, size a, -1, WritableStream true, false, TransformStream true, 0");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.includes('never') + ''", "false");
}

test "what an event handler returns, or throws, does what it does" {
    var page = try fixture.Page.make();
    defer page.end();
    // Only `false` cancels.
    try fixture.expect(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\const cancelled = (value) => { el.onclick = () => value; const e = new Event('click', { cancelable: true }); el.dispatchEvent(e); return e.defaultPrevented; };
        \\[false, undefined, null, 0, '', NaN, true, 'false', {}, new Boolean(false)].map(cancelled).join(' ')
    , "true false false false false false false false false false");
    // onerror on a global, for an ErrorEvent: five arguments, and `true` cancels. For any other event it is a handler like the rest.
    try fixture.expect(page.realm,
        \\const log = [];
        \\const report = (value) => { window.onerror = (...a) => { log.push(a.length); return value; }; const e = new ErrorEvent('error', { message: 'm', cancelable: true }); window.dispatchEvent(e); return e.defaultPrevented; };
        \\log.push(report(true), report(false), report(undefined));
        \\{ window.onerror = (...a) => { log.push(a.length); return true; }; const e = new Event('error', { cancelable: true }); window.dispatchEvent(e); log.push(e.defaultPrevented); }
        \\window.onerror = null;
        \\log.join(' ')
    , "5 5 5 true false false 1 false");
    // beforeunload: a string is the event's returnValue and cancels.
    try fixture.expect(page.realm,
        \\const asked = (value) => { window.onbeforeunload = () => value; const e = document.createEvent('BeforeUnloadEvent'); e.initEvent('beforeunload', false, true); window.dispatchEvent(e); return e.returnValue + ':' + e.defaultPrevented; };
        \\const all = [asked('stay'), asked(undefined), asked(null), asked(false)].join(' ');
        \\window.onbeforeunload = null;
        \\all
    , "stay:true :false :false false:true");
    // A handler that throws is reported once, and the event goes on.
    try fixture.expect(page.realm,
        \\const seen = [];
        \\const heard = (e) => { seen.push('error ' + e.message); e.preventDefault(); };
        \\window.addEventListener('error', heard);
        \\el.onclick = () => { seen.push('handler'); throw new RangeError('once'); };
        \\const next = () => seen.push('next');
        \\el.addEventListener('click', next);
        \\seen.push(el.dispatchEvent(new Event('click', { cancelable: true })));
        \\window.removeEventListener('error', heard); el.removeEventListener('click', next); el.onclick = null;
        \\seen.join(', ')
    , "handler, error RangeError: once, next, true");
    // A handler of another realm runs in that realm, and its value counts.
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.frameHandler = function (e) { globalThis.saw = [this === e.currentTarget, window.event === e, e instanceof Event].join(' '); return false; }; 'ok'");
    const handler = try fixture.global(frame, "frameHandler");
    defer ffi.v8_Global_Dispose(handler);
    try fixture.setGlobal(page.realm, "frameHandler", handler);
    try fixture.expect(page.realm, "el.onclick = frameHandler; const e = new Event('click', { cancelable: true }); [el.dispatchEvent(e), e.defaultPrevented, typeof window.saw].join(' ')", "false true undefined");
    try fixture.expect(frame, "saw", "true true false");
}
