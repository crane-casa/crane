//! What the setup of a stream does once start() has returned (lane str652,
//! GitHub #652, round 3).
//!
//! Streams 4.9.4 SetUpReadableStreamDefaultController steps 10-12 (4.9.5's
//! steps 15-17 for a byte stream, 5.5.4's steps 16-18 for a writable one)
//! resolve a promise with start()'s result and react to it: once it is
//! fulfilled, [[started]] becomes true and the stream pulls, or writes what is
//! queued. A result that is no object resolves that promise with no lookup of
//! `then` and never rejects it, so nothing tells the promise from the microtask
//! its reaction takes:
//! - when start() already closed or errored a readable stream, nothing can see
//!   the microtask either - [[started]] is read by ShouldCallPull alone, after
//!   CanCloseOrEnqueue, which stays false for good - and Crane leaves it out;
//! - otherwise the steps are one realm microtask, with no promise and no
//!   reaction function, in the place the reaction's job would have had.
//!
//! Who keeps the stream meanwhile. The microtask holds the controller: a stream
//! script dropped at once must still get its pull(), and a writable's `closed`
//! must still settle, whenever the collector runs. A readable stream gives that
//! hold back as soon as it is closed, errored or cancelled (ClearAlgorithms),
//! when the steps can no longer do anything; a writable can neither close nor
//! error before its start step has run. Until then every stream was held, with
//! its controller, its reader and a promise, by the task that made it, though
//! script had dropped it: 200,000 of them in the suite's streams.reader row.
//!
//! Pinned here: which streams make a reaction; a finished stream collectable
//! inside the task that made it, an open one kept; and what script sees - the
//! order of its own reactions, desiredSize, pull, a throw after close(), a
//! patched or subclassed Promise - as the spec's steps say. The behaviour tests
//! pass with and without the change.

const std = @import("std");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const protocol = @import("engine");
const ffi = @import("v8").ffi;

/// The native reactions `isolate`'s agent attached so far: with a function
/// made for them, or one of a realm's pool.
fn reactions(isolate: *ffi.Isolate) u64 {
    return ffi.v8_Debug_ReactionFunctionsMade(isolate) + ffi.v8_Debug_ReactionsRearmed(isolate);
}

const Shape = struct { name: []const u8, stream: []const u8, reactions: u64 };

/// The reactions each shape's stream makes while it is constructed - read by
/// script's end, so nothing the stream does later is counted.
fn expectReactions(shapes: []const Shape) !void {
    return expectReactionsBy(.script_end, shapes);
}

fn expectReactionsBy(when: enum { script_end, microtasks_end }, shapes: []const Shape) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (shapes) |shape| {
        var source: [400]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "{{ const kept = []; for (let i = 0; i < 100; i++) kept.push({s}); }} 'ok'", .{shape.stream});
        const before = reactions(page.isolate());
        try rounds_lib.expectEval(page.realm, text, "ok");
        const at_script_end = reactions(page.isolate()) - before;
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        const made = switch (when) {
            .script_end => at_script_end,
            .microtasks_end => reactions(page.isolate()) - before,
        };
        if (made != shape.reactions * 100) {
            std.debug.print("{s}: {d} reactions for 100 streams, not {d}\n", .{ shape.name, made, shape.reactions * 100 });
            wrong = true;
        }
    }
    if (wrong) return error.WrongReactions;
}

test "a stream start() closed or errored, returning no object, makes no reaction" {
    try expectReactions(&.{
        .{ .name = "closed", .stream = "new ReadableStream({ start(c) { c.close(); } })", .reactions = 0 },
        .{ .name = "a chunk, then closed", .stream = "new ReadableStream({ start(c) { c.enqueue(1); c.close(); } })", .reactions = 0 },
        .{ .name = "errored", .stream = "new ReadableStream({ start(c) { c.error(1); } })", .reactions = 0 },
        .{ .name = "closed, a number returned", .stream = "new ReadableStream({ start: (c) => { c.close(); return 7; } })", .reactions = 0 },
        .{ .name = "closed, a string returned", .stream = "new ReadableStream({ start: (c) => { c.close(); return 'x'; } })", .reactions = 0 },
        .{ .name = "closed, null returned", .stream = "new ReadableStream({ start: (c) => { c.close(); return null; } })", .reactions = 0 },
        .{ .name = "closed, a symbol returned", .stream = "new ReadableStream({ start: (c) => { c.close(); return Symbol(); } })", .reactions = 0 },
        .{ .name = "a byte stream, closed", .stream = "new ReadableStream({ type: 'bytes', start(c) { c.close(); } })", .reactions = 0 },
        .{ .name = "a byte stream, a chunk, then closed", .stream = "new ReadableStream({ type: 'bytes', start(c) { c.enqueue(new Uint8Array(4)); c.close(); } })", .reactions = 0 },
        .{ .name = "a byte stream, errored", .stream = "new ReadableStream({ type: 'bytes', start(c) { c.error(1); } })", .reactions = 0 },
    });
}

test "a stream left open, whose start() returned no object, makes no reaction" {
    try expectReactions(&.{
        .{ .name = "left open", .stream = "new ReadableStream({ start(c) { } }, { highWaterMark: 0 })", .reactions = 0 },
        .{ .name = "a chunk, left open", .stream = "new ReadableStream({ start(c) { c.enqueue(1); } }, { highWaterMark: 0 })", .reactions = 0 },
        .{ .name = "no start()", .stream = "new ReadableStream({ }, { highWaterMark: 0 })", .reactions = 0 },
        .{ .name = "left open, a string returned", .stream = "new ReadableStream({ start: () => 'x' }, { highWaterMark: 0 })", .reactions = 0 },
        .{ .name = "a byte stream left open", .stream = "new ReadableStream({ type: 'bytes', start(c) { } })", .reactions = 0 },
        .{ .name = "a body's stream", .stream = "new Response('abc').body", .reactions = 0 },
        .{ .name = "a writable stream", .stream = "new WritableStream()", .reactions = 0 },
        .{ .name = "a writable stream, null returned", .stream = "new WritableStream({ start: () => null })", .reactions = 0 },
        .{ .name = "a writable stream, errored", .stream = "new WritableStream({ start(c) { c.error(1); } })", .reactions = 0 },
    });
}

test "a stream whose start() returned an object keeps its reaction" {
    try expectReactions(&.{
        .{ .name = "open, a promise returned", .stream = "new ReadableStream({ start: () => Promise.resolve() }, { highWaterMark: 0 })", .reactions = 1 },
        .{ .name = "closed, a promise returned", .stream = "new ReadableStream({ start(c) { c.close(); return Promise.resolve(); } })", .reactions = 1 },
        .{ .name = "closed, an object returned", .stream = "new ReadableStream({ start(c) { c.close(); return {}; } })", .reactions = 1 },
        .{ .name = "closed, a function returned", .stream = "new ReadableStream({ start(c) { c.close(); return () => {}; } })", .reactions = 1 },
        .{ .name = "a byte stream, open, an object returned", .stream = "new ReadableStream({ type: 'bytes', start: () => ({}) })", .reactions = 1 },
        .{ .name = "a byte stream, closed, a promise returned", .stream = "new ReadableStream({ type: 'bytes', start(c) { c.close(); return Promise.resolve(); } })", .reactions = 1 },
        .{ .name = "a writable stream, a promise returned", .stream = "new WritableStream({ start: () => Promise.resolve() })", .reactions = 1 },
        .{ .name = "a writable stream, a function returned", .stream = "new WritableStream({ start: () => () => {} })", .reactions = 1 },
    });
}

test "an absent or native pull(), write() or close() makes no reaction" {
    // Each hands back "a promise resolved with undefined", which only the
    // controller's reaction ever sees: its steps are the microtask alone.
    try expectReactionsBy(.microtasks_end, &.{
        .{ .name = "no pull(), room in the queue", .stream = "new ReadableStream()", .reactions = 0 },
        .{ .name = "a byte stream, no pull(), room in the queue", .stream = "new ReadableStream({ type: 'bytes' }, { highWaterMark: 1 })", .reactions = 0 },
        .{ .name = "a body read to its end", .stream = "(() => { const r = new Response('abc').body.getReader(); return [r.read(), r.read()]; })()", .reactions = 0 },
        .{ .name = "a Blob's stream read to its end", .stream = "(() => { const r = new Blob(['abc']).stream().getReader(); return [r.read(), r.read()]; })()", .reactions = 0 },
        .{ .name = "no write(), no close()", .stream = "(() => { const w = new WritableStream().getWriter(); return [w.write(1), w.write(2), w.close()]; })()", .reactions = 0 },
    });
}

var live_before: usize = 0;
var live_after: usize = 0;
var watched: ?*rounds_lib.Page = null;

/// collectNow(), called by script: a full collection and its finalizers inside
/// the calling task - no microtask ran since it began.
fn collectNow(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = info.getIsolate();
    const page = watched orelse return;
    live_before = page.scope.slab.stats().currently_allocated;
    for (0..2) |_| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
    }
    live_after = page.scope.slab.stats().currently_allocated;
}

fn installCollectNow(page: *rounds_lib.Page) !void {
    const isolate = page.isolate();
    const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx orelse return error.NoContext));
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    const scope = ffi.v8_HandleScope_New(isolate) orelse return error.NoScope;
    defer ffi.v8_HandleScope_Dispose(scope);
    const function = ffi.v8_Function_NewWithData(context, collectNow, null, 0) orelse return error.NoFunction;
    defer ffi.v8_Value_Dispose(function);
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const key = ffi.v8_String_NewFromUtf8(isolate, "collectNow", 10) orelse return error.NoString;
    defer ffi.v8_String_Dispose(key);
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), function));
    watched = page;
}

test "a stream start() closed is collected inside the task that made and dropped it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    // One stream, its controller and its reader are three instances each.
    try rounds_lib.expectEval(page.realm,
        \\for (let i = 0; i < 500; i++) new ReadableStream({ start(c) { c.enqueue(1); c.close(); } }).getReader();
        \\collectNow(); 'ok'
    , "ok");
    try testing.expect(live_before >= 1500);
    if (live_after + 1400 > live_before) {
        std.debug.print("{d} instances before the collection, {d} after it: the streams are held\n", .{ live_before, live_after });
        return error.StreamsHeld;
    }
}

/// Runs `source`, which makes at least `made` instances, ends its streams and
/// calls collectNow(): all but a few of them went in that collection, or in
/// one V8 made of its own accord in the same task. What earlier tasks left
/// goes first.
fn expectCollected(page: *rounds_lib.Page, name: []const u8, source: []const u8, made: usize) !bool {
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const start = live_after;
    try rounds_lib.expectEval(page.realm, source, "ok");
    if (live_after <= start + made / 10) return true;
    std.debug.print("{s}: {d} instances, {d} with {d} made, {d} after a collection: the streams are held\n", .{ name, start, live_before, made, live_after });
    return false;
}

test "a stream closed, errored or cancelled after its constructor is collected inside the task that made it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    var held = false;
    // 20,000 streams, as streams.reader's rounds make them: a stream, its
    // controller and its reader each.
    held = !try expectCollected(&page, "20,000 closed",
        \\{ let c; for (let i = 0; i < 20000; i++) { new ReadableStream({ start(k) { c = k; } }).getReader(); c.close(); } }
        \\collectNow(); 'ok'
    , 60000) or held;
    const Ended = struct { name: []const u8, source: []const u8 };
    const ends = [_]Ended{
        .{ .name = "errored", .source = "{ let c; for (let i = 0; i < 500; i++) { new ReadableStream({ start(k) { c = k; } }).getReader(); c.error(1); } } collectNow(); 'ok'" },
        .{ .name = "cancelled", .source = "for (let i = 0; i < 500; i++) new ReadableStream().getReader().cancel(); collectNow(); 'ok'" },
        // The hold goes back once: what ends the stream a second time, in the
        // same task, finds nothing to give.
        .{ .name = "closed, then cancelled and errored", .source = "{ let c; for (let i = 0; i < 500; i++) { const r = new ReadableStream({ start(k) { c = k; } }).getReader(); c.close(); r.cancel(); c.error(1); } } collectNow(); 'ok'" },
        .{ .name = "a byte stream, closed", .source = "{ let c; for (let i = 0; i < 500; i++) { new ReadableStream({ type: 'bytes', start(k) { c = k; } }).getReader(); c.close(); } } collectNow(); 'ok'" },
        .{ .name = "a byte stream, closed, then cancelled", .source = "{ let c; for (let i = 0; i < 500; i++) { const r = new ReadableStream({ type: 'bytes', start(k) { c = k; } }).getReader(); c.close(); r.cancel(); } } collectNow(); 'ok'" },
    };
    for (ends) |ended| held = !try expectCollected(&page, ended.name, ended.source, 1500) or held;
    if (held) return error.StreamsHeld;
}

test "a hold given back early is given once: a stream script still has works on, and all go in the end" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const before = live_after;
    // A second give would end a keep that is not the start step's - the
    // reader's, the pending read's - and the collection would take a stream
    // script still reaches.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = [];
        \\for (const type of [undefined, 'bytes']) for (let i = 0; i < 100; i++) {
        \\  let c; const s = new ReadableStream({ type, start(k) { c = k; } });
        \\  c.close(); const cancelled = s.cancel(); c = null;
        \\  kept.push({ s, cancelled });
        \\}
        \\collectNow(); 'ok'
    , "ok");
    try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm,
        \\collectNow();
        \\for (const { s, cancelled } of kept) { cancelled.then((v) => log.push(v)); s.getReader().read().then(({ done }) => log.push(done)); }
        \\'ok'
    , "ok");
    try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "[log.length, log.filter((v) => v === true).length, log.filter((v) => v === undefined).length].join()", "400,200,200");
    try rounds_lib.expectEval(page.realm, "kept = null; collectNow(); 'ok'", "ok");
    if (live_after > before + 50) {
        std.debug.print("{d} instances before the streams, {d} after them\n", .{ before, live_after });
        return error.StreamsHeld;
    }
}

test "an open stream script dropped is kept until its start step: pull() is called, a writable's promises settle" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const before = live_after;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.pulls = 0; globalThis.settled = []; globalThis.writes = [];
        \\{
        \\  for (let i = 0; i < 50; i++) {
        \\    new ReadableStream({ pull(c) { pulls++; c.close(); } });
        \\    new ReadableStream({ type: 'bytes', pull(c) { pulls += 1000; c.close(); } }, { highWaterMark: 1 });
        \\    new WritableStream({ start(c) { c.error(new RangeError('x')); } }).getWriter().closed.catch((e) => settled.push(e.name));
        \\    new WritableStream({ write(c) { writes.push(c); } }).getWriter().write(i);
        \\  }
        \\}
        \\collectNow(); collectNow();
        \\[pulls, settled.length, writes.length].join()
    , "0,0,0");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "[pulls, settled.length, new Set(settled).size, writes.length].join()", "50050,50,1,50");
    // And no longer than that.
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    if (live_after > before + 50) {
        std.debug.print("{d} instances before the streams, {d} after them\n", .{ before, live_after });
        return error.StreamsHeld;
    }
}

test "a stream its own pull() closes or errors and drops is whole until pull's steps end" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    const before = live_after;
    // The steps that called pull() - the start step's, then a pull reaction's -
    // go on with the controller when it returns, though nothing but their hold
    // reaches it by then.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = [];
        \\for (const type of [undefined, 'bytes']) for (let i = 0; i < 20; i++) {
        \\  new ReadableStream({ type, pull(c) { log.push(1); c.close(); c = null; collectNow(); } }, { highWaterMark: 1 });
        \\  let first = true;
        \\  new ReadableStream({ type, pull(c) { log.push(2); if (first) { first = false; c.enqueue(new Uint8Array(1)); } else { c.error(1); c = null; collectNow(); } } }, { highWaterMark: 5 });
        \\}
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); log.reduce((a, b) => a + b)", "200");
    if (live_after > before + 50) {
        std.debug.print("{d} instances before the streams, {d} after them\n", .{ before, live_after });
        return error.StreamsHeld;
    }
}

test "a stream collected at the end of its start(), before its constructor returns, is whole" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try installCollectNow(&page);
    defer watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = [];
        \\class Sub extends ReadableStream { get mine() { return 'sub'; } }
        \\for (const S of [ReadableStream, Sub]) {
        \\  const s = new S({ start(c) { c.enqueue('x'); c.close(); collectNow(); } });
        \\  collectNow();
        \\  log.push(s instanceof S, s.mine, s.locked);
        \\  s.getReader().read().then(({ value, done }) => log.push(value, done));
        \\}
        \\'ok'
    , "ok");
    try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "log.map(String).join()", "true,undefined,false,true,sub,false,x,false,x,false");
}

const Case = struct { name: []const u8, source: []const u8, expected: []const u8 };

/// Each case pushes to `log`; what it holds after the task and its microtasks.
fn expectLogs(cases: []const Case) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (cases) |case| {
        var source: [2000]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "globalThis.log = [];\n{{ {s} }}\n'ok'", .{case.source});
        try rounds_lib.expectEval(page.realm, text, "ok");
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        rounds_lib.expectEval(page.realm, "log.map(String).join()", case.expected) catch {
            std.debug.print("in the case: {s}\n", .{case.name});
            wrong = true;
        };
    }
    if (wrong) return error.WrongLog;
}

test "what script sees of a stream start() closed is what the spec's steps show" {
    try expectLogs(&.{
        .{
            .name = "the order of script's own reactions around it",
            .source =
            \\Promise.resolve().then(() => log.push('before'));
            \\const r = new ReadableStream({ start(c) { c.enqueue('x'); c.close(); } }).getReader();
            \\r.closed.then(() => log.push('closed'));
            \\r.read().then((v) => log.push(v.value + ' ' + v.done));
            \\r.read().then((v) => log.push(v.value + ' ' + v.done));
            \\Promise.resolve().then(() => log.push('after'));
            ,
            .expected = "before,closed,x false,undefined true,after",
        },
        .{
            .name = "the order over several turns, a stream made in a microtask",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\turn('a', 3);
            \\Promise.resolve().then(() => { new ReadableStream({ start(c) { c.close(); } }).getReader().closed.then(() => log.push('closed')); });
            \\turn('b', 3);
            ,
            .expected = "a3,b3,a2,closed,b2,a1,b1",
        },
        .{
            .name = "desiredSize in start(), after it and after the microtasks",
            .source =
            \\const sizes = (start, hwm) => { let c; new ReadableStream({ start(k) { c = k; start(k); log.push(k.desiredSize); } }, { highWaterMark: hwm }); log.push(c.desiredSize); Promise.resolve().then(() => log.push(c.desiredSize)); };
            \\sizes((k) => { k.enqueue(1); k.close(); }, 5);
            \\sizes((k) => k.close(), 5);
            \\sizes((k) => k.error(1), 5);
            ,
            .expected = "4,4,0,0,null,null,4,0,null",
        },
        .{
            .name = "pull() is never called",
            .source =
            \\const pull = () => { log.push('pull'); };
            \\for (const type of [undefined, 'bytes']) {
            \\  const r = new ReadableStream({ type, start(c) { c.enqueue(new Uint8Array(2)); c.close(); }, pull }, { highWaterMark: 9 }).getReader();
            \\  (async () => { let n = 0; while (!(await r.read()).done) n++; log.push(n); })();
            \\}
            ,
            .expected = "1,1",
        },
        .{
            .name = "a throw after close() is the constructor's",
            .source =
            \\for (const type of [undefined, 'bytes']) try { new ReadableStream({ type, start(c) { c.close(); throw new RangeError('x'); } }); log.push('made'); } catch (e) { log.push(e.name); }
            ,
            .expected = "RangeError,RangeError",
        },
        .{
            .name = "error() after close(): the chunk not read yet is lost, a closed stream stays closed",
            .source =
            \\const read = (start) => new ReadableStream({ start }).getReader().read().then((v) => log.push(v.done), (e) => log.push(e.name));
            \\read((c) => { c.enqueue(1); c.close(); c.error(new RangeError('x')); });
            \\read((c) => { c.close(); c.error(new RangeError('x')); });
            ,
            .expected = "RangeError,true",
        },
        .{
            .name = "a rejected promise returned after close() errors a stream whose chunk is not read yet",
            .source =
            \\const late = (start) => { const r = new ReadableStream({ start }).getReader(); Promise.resolve().then(() => {}).then(() => {}).then(() => {}).then(() => {}).then(() => r.read()).then((v) => log.push(v.value + ' ' + v.done), (e) => log.push(e.name)); };
            \\late((c) => { c.enqueue(1); c.close(); return Promise.reject(new RangeError('x')); });
            \\late((c) => { c.enqueue(2); c.close(); });
            \\late((c) => { c.close(); return Promise.reject(new RangeError('x')); });
            ,
            .expected = "RangeError,2 false,undefined true",
        },
        .{
            .name = "a thenable's then is looked up once and called once",
            .source =
            \\const thenable = (to, name) => Object.defineProperty(to, 'then', { get() { log.push('get ' + name); return (r) => { log.push('then ' + name); r(); }; } });
            \\new ReadableStream({ start(c) { c.close(); return thenable({}, 'object'); } });
            \\new ReadableStream({ start(c) { c.close(); return thenable(() => {}, 'function'); } });
            \\log.push('made');
            ,
            .expected = "get object,get function,made,then object,then function",
        },
        .{
            .name = "a patched Promise, and a then on every prototype a primitive has, are not asked",
            .source =
            \\const saved = [Promise.prototype.then, Promise.resolve, Promise.prototype.constructor];
            \\const protos = [Object.prototype, Number.prototype, String.prototype, Symbol.prototype];
            \\Promise.prototype.then = function (...a) { log.push('then'); return saved[0].apply(this, a); };
            \\Promise.resolve = function (...a) { log.push('resolve'); return saved[1].apply(this, a); };
            \\Object.defineProperty(Promise.prototype, 'constructor', { configurable: true, get() { log.push('constructor'); return saved[2]; } });
            \\for (const p of protos) Object.defineProperty(p, 'then', { configurable: true, get() { log.push('get then'); } });
            \\for (const type of [undefined, 'bytes']) for (const value of [undefined, null, 1, 'x', Symbol()]) new ReadableStream({ type, start: (c) => { c.close(); return value; } });
            \\for (const p of protos) delete p.then;
            \\Promise.prototype.then = saved[0]; Promise.resolve = saved[1];
            \\Object.defineProperty(Promise.prototype, 'constructor', { configurable: true, writable: true, value: saved[2] });
            \\log.push('made');
            ,
            .expected = "made",
        },
        .{
            .name = "a subclassed promise start() returned is resolved through its own then",
            .source =
            \\class P extends Promise { then(...a) { log.push('P.then'); return super.then(...a); } }
            \\new ReadableStream({ start(c) { c.close(); return P.resolve(); } });
            \\log.push('made');
            ,
            .expected = "made,P.then",
        },
    });
}

test "the start step runs where the reaction to a resolved promise would" {
    try expectLogs(&.{
        .{
            .name = "a readable stream left open",
            .source =
            \\Promise.resolve().then(() => log.push('before'));
            \\new ReadableStream({ pull() { log.push('pull'); } });
            \\Promise.resolve().then(() => log.push('after'));
            ,
            .expected = "before,pull,after",
        },
        .{
            .name = "a byte stream left open, start() returning each kind of primitive",
            .source =
            \\for (const value of [undefined, null, 1, 'x', true]) {
            \\  Promise.resolve().then(() => log.push('before'));
            \\  new ReadableStream({ type: 'bytes', start: () => value, pull() { log.push('pull'); } }, { highWaterMark: 1 });
            \\  Promise.resolve().then(() => log.push('after'));
            \\}
            ,
            .expected = "before,pull,after,before,pull,after,before,pull,after,before,pull,after,before,pull,after",
        },
        .{
            .name = "streams made one after another start in that order, whatever their kind",
            .source =
            \\new WritableStream({ write(c) { log.push(c); } }).getWriter().write('writable');
            \\new ReadableStream({ pull() { log.push('readable'); } });
            \\queueMicrotask(() => log.push('queued'));
            \\new ReadableStream({ type: 'bytes', pull() { log.push('bytes'); } }, { highWaterMark: 1 });
            \\new WritableStream({ close() { log.push('closed'); } }).getWriter().close();
            ,
            .expected = "writable,readable,queued,bytes,closed",
        },
        .{
            .name = "a promise start() returned is adopted: two turns later",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\turn('a', 4);
            \\new ReadableStream({ start: () => Promise.resolve(), pull() { log.push('pull'); } });
            \\turn('b', 4);
            ,
            .expected = "a4,b4,a3,b3,a2,pull,b2,a1,b1",
        },
        .{
            .name = "a writable stream: the write queued before it started",
            .source =
            \\Promise.resolve().then(() => log.push('before'));
            \\const w = new WritableStream({ write(c) { log.push('write ' + c); } }).getWriter();
            \\w.write(1);
            \\Promise.resolve().then(() => log.push('after'));
            ,
            .expected = "before,write 1,after",
        },
        .{
            .name = "a writable stream errored in start(): closed rejects after the start step, not in it",
            .source =
            \\Promise.resolve().then(() => log.push('before'));
            \\const w = new WritableStream({ start(c) { c.error(new RangeError('x')); } }).getWriter();
            \\w.closed.catch((e) => log.push('closed ' + e.name));
            \\w.ready.catch((e) => log.push('ready ' + e.name));
            \\Promise.resolve().then(() => log.push('after'));
            ,
            .expected = "before,ready RangeError,after,closed RangeError",
        },
        .{
            .name = "a transform stream's sides start after two turns more: startPromise is a promise",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\turn('a', 5);
            \\const t = new TransformStream({ transform(c, k) { log.push('transform ' + c); k.enqueue(c); } });
            \\t.writable.getWriter().write(1);
            \\t.readable.getReader().read().then(({ value }) => log.push('read ' + value));
            \\turn('b', 5);
            ,
            .expected = "a5,b5,a4,b4,a3,b3,a2,transform 1,b2,a1,read 1,b1",
        },
        .{
            .name = "a body's chunk and its end, from one native pull",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\turn('a', 4);
            \\const r = new Response('x').body.getReader();
            \\r.read().then(({ value }) => log.push('chunk ' + value.length));
            \\r.read().then(({ done }) => log.push('done ' + done));
            \\turn('b', 4);
            ,
            .expected = "a4,b4,a3,chunk 1,done true,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a native pull and what follows it, chunk by chunk",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\const r = new Blob(['x'.repeat(200000)]).stream().getReader();
            \\turn('a', 6);
            \\(async () => { for (let k = 0; ; k++) { const { done } = await r.read(); log.push(done ? 'end' : 'chunk'); if (done) break; } })();
            \\turn('b', 6);
            ,
            .expected = "a6,b6,chunk,a5,b5,chunk,a4,b4,chunk,a3,b3,chunk,a2,b2,end,a1,b1",
        },
        .{
            .name = "a writable stream with no write() and no close(): each write takes a turn",
            .source =
            \\const turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
            \\turn('a', 4);
            \\const w = new WritableStream().getWriter();
            \\w.write(1).then(() => log.push('write 1'));
            \\w.write(2).then(() => log.push('write 2'));
            \\w.close().then(() => log.push('close'));
            \\turn('b', 4);
            ,
            .expected = "a4,b4,a3,b3,a2,write 1,b2,a1,write 2,b1,close",
        },
        .{
            .name = "closed in the task that made it: script's own reactions only",
            .source =
            \\Promise.resolve().then(() => log.push('before'));
            \\let c; const r = new ReadableStream({ start(k) { c = k; }, pull() { log.push('pull'); } }).getReader();
            \\r.closed.then(() => log.push('closed'));
            \\c.close();
            \\Promise.resolve().then(() => log.push('after'));
            ,
            .expected = "before,closed,after",
        },
        .{
            .name = "a chunk enqueued and close() asked before the start step",
            .source =
            \\let c; const r = new ReadableStream({ start(k) { c = k; }, pull() { log.push('pull'); } }, { highWaterMark: 9 }).getReader();
            \\c.enqueue('x'); c.close();
            \\(async () => { for (;;) { const { value, done } = await r.read(); log.push(value, done); if (done) break; } })();
            ,
            .expected = "x,false,undefined,true",
        },
        .{
            .name = "a patched Promise, and a then on every prototype a primitive has, are not asked",
            .source =
            \\const saved = [Promise.prototype.then, Promise.resolve, Promise.prototype.constructor];
            \\const protos = [Object.prototype, Number.prototype, String.prototype, Symbol.prototype];
            \\Promise.prototype.then = function (...a) { log.push('then'); return saved[0].apply(this, a); };
            \\Promise.resolve = function (...a) { log.push('resolve'); return saved[1].apply(this, a); };
            \\Object.defineProperty(Promise.prototype, 'constructor', { configurable: true, get() { log.push('constructor'); return saved[2]; } });
            \\for (const p of protos) Object.defineProperty(p, 'then', { configurable: true, get() { log.push('get then'); } });
            \\for (const value of [undefined, null, 1, 'x', Symbol()]) { new ReadableStream({ start: () => value }); new ReadableStream({ type: 'bytes', start: () => value }); new WritableStream({ start: () => value }); }
            \\for (const p of protos) delete p.then;
            \\Promise.prototype.then = saved[0]; Promise.resolve = saved[1];
            \\Object.defineProperty(Promise.prototype, 'constructor', { configurable: true, writable: true, value: saved[2] });
            \\log.push('made');
            ,
            .expected = "made",
        },
    });
}
