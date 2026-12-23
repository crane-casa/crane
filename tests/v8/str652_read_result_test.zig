//! A read's result, made and handed over in one call (lane str652, GitHub
//! #652): engine.resolveHeldPromiseWithDictionary for a read that waited,
//! engine.createPromiseResolvedWithDictionary for one answered in the call.
//!
//! Streams 4.4.3 read() resolves its promise with «[ "value" → chunk, "done" →
//! false ]», a ReadableStreamReadResult: WebIDL 3.2.17 makes it an ordinary
//! object of the promise's realm, its members own data properties in
//! lexicographic order - script can tell all of it, and the first test pins
//! it, for an iterator's result too (ECMA-262 CreateIterResultObject: value
//! first). The realm is the promise's: the reader's. The object used to be
//! made in whichever realm the chunk came from, so a reader of one realm on a
//! stream of another gave a read that waited an object of the stream's.
//!
//! The last test counts the realms entered for a read: two of them were the
//! result object's.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const rounds_lib = @import("handle_rounds.zig");

fn turns(page: *rounds_lib.Page) !void {
    for (0..6) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "a read's result is an ordinary object, its members in order" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-result.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = [];
        \\const describe = (r) => Object.getPrototypeOf(r) === Object.prototype && Object.isExtensible(r) &&
        \\  Reflect.ownKeys(r).map((k) => { const d = Object.getOwnPropertyDescriptor(r, k); return [k, String(d.value), d.writable, d.enumerable, d.configurable].join(':'); }).join(' ');
        \\const tell = (name, promise) => promise.then((r) => told.push(name + ' ' + describe(r)), (e) => told.push(name + ' threw ' + e));
        \\const queued = new ReadableStream({ start(c) { c.enqueue('a'); c.close(); } }).getReader();
        \\tell('queued', queued.read()); tell('closed', queued.read());
        \\let later;
        \\const waiting = new ReadableStream({ start(c) { later = c; } }).getReader();
        \\tell('waiting', waiting.read()); tell('waiting to close', waiting.read());
        \\later.enqueue(5); later.close();
        \\const byob = new ReadableStream({ type: 'bytes', start(c) { c.enqueue(new Uint8Array([1, 2])); c.close(); } }).getReader({ mode: 'byob' });
        \\tell('byob', byob.read(new Uint8Array(4)));
        \\const iterated = new ReadableStream({ start(c) { c.enqueue('b'); c.close(); } })[Symbol.asyncIterator]();
        \\tell('iterated', iterated.next()); tell('iterated to its end', iterated.next());
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "told.sort().join('\\n')",
        \\byob done:false:true:true:true value:1,2:true:true:true
        \\closed done:true:true:true:true value:undefined:true:true:true
        \\iterated to its end value:undefined:true:true:true done:true:true:true:true
        \\iterated value:b:true:true:true done:false:true:true:true
        \\queued done:false:true:true:true value:a:true:true:true
        \\waiting done:false:true:true:true value:5:true:true:true
        \\waiting to close done:true:true:true:true value:undefined:true:true:true
    );
}

test "resolving with a read's result asks for its then" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-result-then.test");
    defer page.end();
    // ECMA-262 27.2.1.3.2 step 9: Get(resolution, "then"), at the resolution.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = [];
        \\const reader = new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); } }).getReader();
        \\Object.defineProperty(Object.prototype, 'then', { configurable: true, get() { told.push('then of ' + this.value); } });
        \\const read = reader.read();
        \\told.push('read');
        \\delete Object.prototype.then;
        \\Object.prototype.then = function (resolve) { told.push('called for ' + this.value); delete Object.prototype.then; resolve('stolen'); };
        \\reader.read().then((v) => told.push(v));
        \\read.then((r) => told.push(r.value));
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "told.join()", "then of a,read,called for b,a,stolen");
}

/// `name`, a global of `from`'s script, given to `to`'s script under the same
/// name: the object itself.
fn give(from: runtime.Context, to: runtime.Context, name: []const u8) !void {
    const held = try protocol.evaluateClassicScript(from, .{ .utf8 = name }, "", null, .{ .report = ignore });
    defer held.release();
    const isolate = ffi.v8_Isolate_GetCurrent().?;
    const context: *ffi.Context = @ptrCast(@alignCast(to.engine_ctx.?));
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.NoString;
    defer ffi.v8_Value_Dispose(@ptrCast(key));
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(@alignCast(held.value.handle.ptr))));
}

fn ignore(_: ?*anyopaque, info: *const protocol.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

test "a read's result is the reader's realm's, whichever realm the chunk came from" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-result-realms.test");
    defer page.end();
    ffi.v8_Isolate_Enter(page.isolate());
    defer ffi.v8_Isolate_Exit(page.isolate());
    const other = try page.newRealm("https://str652-result-realms.test");
    defer protocol.destroyWindowRealm(other, .global_detached);
    try rounds_lib.expectEval(page.realm, "globalThis.stream = new ReadableStream({ start(c) { globalThis.later = c; c.enqueue('queued'); } }); 'ok'", "ok");
    try give(page.realm, other, "stream");
    try give(page.realm, other, "later");
    try rounds_lib.expectEval(other,
        \\globalThis.told = [];
        \\const reader = new ReadableStreamDefaultReader(stream);
        \\const tell = (r) => told.push(String(r.value) + ' ' + (Object.getPrototypeOf(r) === Object.prototype));
        \\reader.read().then(tell);
        \\reader.read().then(tell);
        \\reader.read().then(tell);
        \\later.enqueue('waiting');
        \\later.close();
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(other, "told.join()", "queued true,waiting true,undefined true");
}

test "a read enters no realm for its result" {
    if (builtin.mode != .debug) return error.SkipZigTest; // the counter is Debug's
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-result-count.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\const c = new ReadableStream({ start(c) { for (let i = 0; i < 101; i++) c.enqueue(i); c.close(); } }, { highWaterMark: 200 });
        \\globalThis.reader = c.getReader();
        \\reader.read();
        \\'ok'
    , "ok");
    try turns(&page);
    const before = ffi.v8_Debug_RealmContextsEntered(page.isolate());
    try rounds_lib.expectEval(page.realm, "for (let i = 0; i < 100; i++) reader.read(); 'ok'", "ok");
    const entered = ffi.v8_Debug_RealmContextsEntered(page.isolate()) - before;
    // The script's own evaluation is a handful.
    errdefer std.debug.print("{d} realms entered for 100 reads\n", .{entered});
    try testing.expect(entered < 150);
}
