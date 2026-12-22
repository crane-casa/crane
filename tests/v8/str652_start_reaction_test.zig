//! A ReadableStream whose start() closed or errored it needs no start reaction
//! (lane str652, GitHub #652, round 3).
//!
//! Streams 4.9.4 SetUpReadableStreamDefaultController steps 10-12 (and 4.9.5's
//! steps 15-17 for a byte stream) resolve a promise with start()'s result and
//! react to it: once it is fulfilled, [[started]] becomes true and
//! CallPullIfNeeded runs. When start() already closed or errored the stream
//! and returned no object, nothing can see those steps: a primitive resolves a
//! promise with no lookup of `then`, [[started]] is read by ShouldCallPull
//! alone - after CanCloseOrEnqueue, which stays false for good - and so the
//! pull they might make never comes. Crane leaves them out. Until then every
//! such stream was held, with its controller, its reader and a promise, by the
//! microtask queue until the task that made it ended, though script had
//! dropped it: 200,000 of them in the suite's streams.reader row.
//!
//! What must hold, pinned here: no reaction for such a stream, and its objects
//! collectable inside the task that made it; the reaction kept for a stream
//! left open, for a start() that returned an object (a promise, a thenable, a
//! function: `then` is looked up, and a rejection errors a stream whose chunks
//! are not read yet); and what script sees - the order of its own reactions,
//! desiredSize, pull, a throw after close(), a patched or subclassed Promise -
//! as the spec's steps say. The behaviour tests pass with and without the
//! change.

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
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (shapes) |shape| {
        var source: [400]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "{{ const kept = []; for (let i = 0; i < 100; i++) kept.push({s}); }} 'ok'", .{shape.stream});
        const before = reactions(page.isolate());
        try rounds_lib.expectEval(page.realm, text, "ok");
        const made = reactions(page.isolate()) - before;
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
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

test "a stream left open, or whose start() returned an object, keeps its reaction" {
    try expectReactions(&.{
        .{ .name = "left open", .stream = "new ReadableStream({ start(c) { } }, { highWaterMark: 0 })", .reactions = 1 },
        .{ .name = "a chunk, left open", .stream = "new ReadableStream({ start(c) { c.enqueue(1); } })", .reactions = 1 },
        .{ .name = "no start()", .stream = "new ReadableStream({ }, { highWaterMark: 0 })", .reactions = 1 },
        .{ .name = "closed, a promise returned", .stream = "new ReadableStream({ start(c) { c.close(); return Promise.resolve(); } })", .reactions = 1 },
        .{ .name = "closed, an object returned", .stream = "new ReadableStream({ start(c) { c.close(); return {}; } })", .reactions = 1 },
        .{ .name = "closed, a function returned", .stream = "new ReadableStream({ start(c) { c.close(); return () => {}; } })", .reactions = 1 },
        .{ .name = "a byte stream left open", .stream = "new ReadableStream({ type: 'bytes', start(c) { } })", .reactions = 1 },
        .{ .name = "a byte stream, closed, a promise returned", .stream = "new ReadableStream({ type: 'bytes', start(c) { c.close(); return Promise.resolve(); } })", .reactions = 1 },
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
