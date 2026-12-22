//! The turns a TransformStream's steps take, seen from script (lane str652,
//! GitHub #652, round 3).
//!
//! Streams 6.4 describes a transform with promises script never has: the
//! [[backpressureChangePromise]] a write waits for and a pull hands back
//! (6.4.3 TransformStreamDefaultSinkWriteAlgorithm step 3, 6.4.4), the result
//! of reacting to it, and the result of reacting to what the transform
//! algorithm returned (6.4.2 TransformStreamDefaultControllerPerformTransform
//! step 2). Script can tell one thing of them: how many microtasks pass, and
//! which of its own run between. Each case sets two chains of script's own
//! reactions around the stream - `a` before it, `b` after - so a step that
//! comes one turn early or late changes the log.
//!
//! Written and green on the code that made an engine promise for each of
//! them, before `runtime.InternalPromise` took their place.

const std = @import("std");
const rounds_lib = @import("handle_rounds.zig");
const protocol = @import("engine");

const Case = struct { name: []const u8, source: []const u8, expected: []const u8 };

/// Script every case starts with: `turn('a', n)` logs a<n>..a1, one a turn;
/// `told(name, promise)` logs how the promise settled.
const prelude =
    \\globalThis.log = [];
    \\globalThis.turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
    \\globalThis.told = (name, p) => p.then((v) => log.push(name + (v && 'done' in v ? ' ' + (v.done ? 'end' : v.value) : '')), (e) => log.push(name + '! ' + (e?.name ?? e)));
    \\'ok'
;

fn expectLogs(cases: []const Case) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (cases) |case| {
        try rounds_lib.expectEval(page.realm, prelude, "ok");
        var source: [2500]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "{{ {s} }}\n'ok'", .{case.source});
        try rounds_lib.expectEval(page.realm, text, "ok");
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        const got = try rounds_lib.evalOwned(page.realm, "log.join()");
        defer std.testing.allocator.free(got);
        if (std.mem.eql(u8, got, case.expected)) continue;
        std.debug.print("in the case: {s}\n  {s}\n", .{ case.name, got });
        wrong = true;
    }
    if (wrong) return error.WrongTurns;
}

test "a chunk's turns through a transform, with room and without" {
    try expectLogs(&.{
        .{
            .name = "room on the readable side: no write waits",
            .source =
            \\turn('a', 8);
            \\const t = new TransformStream({ transform(c, k) { log.push('t' + c); k.enqueue(c); } }, undefined, { highWaterMark: 5 });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\for (let i = 1; i <= 3; i++) told('w' + i, w.write(i));
            \\for (let i = 1; i <= 3; i++) told('r', r.read());
            \\turn('b', 8);
            ,
            .expected = "a8,b8,a7,b7,a6,b6,a5,t1,b5,a4,r 1,b4,a3,b3,a2,t2,b2,a1,w1,r 2,b1,t3,w2,r 3,w3",
        },
        .{
            .name = "no room: each write waits for a pull",
            .source =
            \\turn('a', 14);
            \\const t = new TransformStream({ transform(c, k) { log.push('t' + c); k.enqueue(c); } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\for (let i = 1; i <= 3; i++) told('w' + i, w.write(i));
            \\(async () => { for (;;) { const { value, done } = await r.read(); log.push(done ? 'end' : 'r' + value); if (done) break; } })();
            \\told('close', w.close());
            \\turn('b', 14);
            ,
            .expected = "a14,b14,a13,b13,a12,b12,a11,t1,b11,a10,r1,b10,a9,b9,a8,t2,b8,a7,w1,r2,b7,a6,t3,b6,a5,w2,r3,b5,a4,b4,a3,w3,b3,a2,end,b2,a1,close,b1",
        },
        .{
            .name = "a write that waits before anything reads",
            .source =
            \\const t = new TransformStream();
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1));
            \\told('w2', w.write(2));
            \\const later = (k) => k ? Promise.resolve().then(() => later(k - 1)) : (turn('a', 8), told('r', r.read()), told('ready', w.ready), turn('b', 8));
            \\later(6);
            ,
            .expected = "a8,b8,a7,r 1,b7,a6,b6,a5,b5,a4,w1,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "transform() returns a promise that settles two turns later",
            .source =
            \\turn('a', 9);
            \\const t = new TransformStream({ transform(c, k) { k.enqueue(c); return Promise.resolve().then(() => {}).then(() => log.push('t' + c)); } }, undefined, { highWaterMark: 5 });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2));
            \\told('r', r.read());
            \\turn('b', 9);
            ,
            .expected = "a9,b9,a8,b8,a7,b7,a6,b6,a5,r 1,b5,a4,t1,b4,a3,b3,a2,b2,a1,b1,w1,t2,w2",
        },
        .{
            .name = "a native transformer",
            .source =
            \\turn('a', 8);
            \\const t = new TextDecoderStream();
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(new Uint8Array([120]))); told('r', r.read()); told('close', w.close()); told('r', r.read());
            \\turn('b', 8);
            ,
            .expected = "a8,b8,a7,b7,a6,b6,a5,b5,a4,r x,b4,a3,b3,a2,b2,a1,w1,b1,r end,close",
        },
        .{
            .name = "two transforms in a pipe",
            .source =
            \\turn('a', 24);
            \\let n = 0;
            \\const source = new ReadableStream({ pull(c) { if (n++ < 2) c.enqueue(n); else c.close(); } });
            \\const step = (name) => new TransformStream({ transform(c, k) { log.push(name + c); k.enqueue(c); } });
            \\told('piped', source.pipeThrough(step('x')).pipeThrough(step('y')).pipeTo(new WritableStream({ write(c) { log.push('sink' + c); } })));
            \\turn('b', 24);
            ,
            .expected = "a24,b24,a23,b23,a22,b22,a21,x1,b21,a20,y1,b20,a19,sink1,b19,a18,b18,a17,b17,a16,x2,b16,a15,y2,b15,a14,sink2,b14,a13,b13,a12,b12,a11,b11,a10,b10,a9,b9,a8,b8,a7,b7,a6,b6,a5,b5,a4,piped,b4,a3,b3,a2,b2,a1,b1",
        },
    });
}

test "the turns of a transform that fails or is stopped" {
    try expectLogs(&.{
        .{
            .name = "transform() throws",
            .source =
            \\turn('a', 8);
            \\const t = new TransformStream({ transform() { throw new RangeError('x'); } }, undefined, { highWaterMark: 1 });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('r', r.read());
            \\turn('b', 8);
            ,
            .expected = "a8,b8,a7,b7,a6,b6,a5,b5,a4,b4,a3,r! RangeError,b3,a2,b2,a1,w1! RangeError,w2! RangeError,closed! RangeError,b1",
        },
        .{
            .name = "transform() returns a rejected promise, after a wait for room",
            .source =
            \\turn('a', 9);
            \\const t = new TransformStream({ transform() { return Promise.reject(new RangeError('x')); } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('r', r.read());
            \\turn('b', 9);
            ,
            .expected = "a9,b9,a8,b8,a7,b7,a6,b6,a5,b5,a4,b4,a3,b3,a2,r! RangeError,b2,a1,b1,w1! RangeError,w2! RangeError,closed! RangeError",
        },
        .{
            .name = "terminate() while a write waits for room",
            .source =
            \\let k; const t = new TransformStream({ start(c) { k = c; } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('ended', r.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 6), k.terminate(), turn('b', 6));
            \\later(6);
            ,
            .expected = "a6,ended,b6,a5,b5,a4,w1! TypeError,w2! TypeError,closed! TypeError,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "error() while a write waits for room",
            .source =
            \\let k; const t = new TransformStream({ start(c) { k = c; } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('ended', r.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 6), k.error(new RangeError('x')), turn('b', 6));
            \\later(6);
            ,
            .expected = "a6,ended! RangeError,b6,a5,b5,a4,w1! RangeError,w2! RangeError,closed! RangeError,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "abort() while a write waits for room",
            .source =
            \\const t = new TransformStream({ cancel(e) { log.push('cancel ' + e); } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('ended', r.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 9), told('abort', w.abort('why')), turn('b', 9));
            \\later(6);
            ,
            .expected = "a9,b9,a8,b8,a7,b7,a6,b6,a5,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "cancel() while a write waits for room",
            .source =
            \\const t = new TransformStream({ cancel(e) { log.push('cancel ' + e); } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('ended', r.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 9), told('cancelled', r.cancel('why')), turn('b', 9));
            \\later(6);
            ,
            .expected = "cancel why,a9,ended,b9,a8,b8,a7,cancelled,b7,a6,w1! why,w2! why,closed! why,b6,a5,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "an enqueue the readable side's size() refuses",
            .source =
            \\turn('a', 8);
            \\const t = new TransformStream({ transform(c, k) { try { k.enqueue(c); } catch (e) { log.push('caught ' + e.name); throw e; } } }, undefined, { highWaterMark: 2, size() { return -1; } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed); told('r', r.closed);
            \\turn('b', 8);
            ,
            .expected = "a8,b8,a7,b7,a6,b6,a5,caught RangeError,b5,a4,r! RangeError,b4,a3,b3,a2,b2,a1,w1! RangeError,w2! RangeError,closed! RangeError,b1",
        },
    });
}

test "the turns of script's own pull(), write() and close(): one after a promise they return settles" {
    try expectLogs(&.{
        .{
            .name = "pull() returns nothing: pulled again a turn later",
            .source =
            \\turn('a', 6);
            \\let n = 0;
            \\new ReadableStream({ pull(c) { log.push('pull'); if (++n < 4) c.enqueue(n); } }, { highWaterMark: 9 });
            \\turn('b', 6);
            ,
            .expected = "a6,pull,b6,a5,pull,b5,a4,pull,b4,a3,pull,b3,a2,b2,a1,b1",
        },
        .{
            .name = "pull() returns a promise",
            .source =
            \\turn('a', 9);
            \\let n = 0;
            \\new ReadableStream({ async pull(c) { log.push('pull'); if (++n < 4) c.enqueue(n); } }, { highWaterMark: 9 });
            \\turn('b', 9);
            ,
            .expected = "a9,pull,b9,a8,b8,a7,b7,a6,pull,b6,a5,b5,a4,b4,a3,pull,b3,a2,b2,a1,b1,pull",
        },
        .{
            .name = "a byte stream's pull() returns nothing, then a promise",
            .source =
            \\turn('a', 8);
            \\let n = 0;
            \\new ReadableStream({ type: 'bytes', pull(c) { log.push('pull'); if (++n < 5) c.enqueue(new Uint8Array(1)); if (n > 2) return Promise.resolve(); } }, { highWaterMark: 9 });
            \\turn('b', 8);
            ,
            .expected = "a8,pull,b8,a7,pull,b7,a6,pull,b6,a5,b5,a4,b4,a3,pull,b3,a2,b2,a1,b1,pull",
        },
        .{
            .name = "write() and close() return nothing",
            .source =
            \\turn('a', 6);
            \\const w = new WritableStream({ write(c) { log.push('write ' + c); }, close() { log.push('close'); } }).getWriter();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.close());
            \\turn('b', 6);
            ,
            .expected = "a6,write 1,b6,a5,write 2,b5,a4,w1,close,b4,a3,w2,b3,a2,closed,b2,a1,b1",
        },
        .{
            .name = "write() and close() return promises",
            .source =
            \\turn('a', 9);
            \\const w = new WritableStream({ async write(c) { log.push('write ' + c); }, close() { log.push('close'); return Promise.resolve(); } }).getWriter();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.close());
            \\turn('b', 9);
            ,
            .expected = "a9,write 1,b9,a8,b8,a7,b7,a6,write 2,b6,a5,w1,b5,a4,b4,a3,close,b3,a2,w2,b2,a1,b1,closed",
        },
        .{
            .name = "write() returns a thenable, then a rejected promise",
            .source =
            \\turn('a', 9);
            \\const w = new WritableStream({ write(c) { log.push('write ' + c); return c === 1 ? { then(r) { log.push('then'); r(); } } : Promise.reject(new RangeError('x')); } }).getWriter();
            \\told('w1', w.write(1)); told('w2', w.write(2)); told('closed', w.closed);
            \\turn('b', 9);
            ,
            .expected = "a9,write 1,b9,a8,then,b8,a7,write 2,b7,a6,w1,b6,a5,b5,a4,b4,a3,w2! RangeError,closed! RangeError,b3,a2,b2,a1,b1",
        },
        .{
            .name = "pull() throws, write() throws",
            .source =
            \\turn('a', 5);
            \\told('r', new ReadableStream({ pull() { throw new RangeError('x'); } }).getReader().closed);
            \\const w = new WritableStream({ write() { throw new RangeError('x'); } }).getWriter();
            \\told('w1', w.write(1)); told('closed', w.closed);
            \\turn('b', 5);
            ,
            .expected = "a5,b5,a4,b4,a3,r! RangeError,w1! RangeError,closed! RangeError,b3,a2,b2,a1,b1",
        },
    });
}

test "a transform stream's sides start when what its start() returned has settled" {
    try expectLogs(&.{
        .{
            .name = "each kind of result",
            .source =
            \\const make = (name, start) => {
            \\  const t = new TransformStream({ start, transform(c, k) { log.push(name + ' ' + c); k.enqueue(c); } }, undefined, { highWaterMark: 1 });
            \\  t.writable.getWriter().write(1);
            \\};
            \\turn('a', 8);
            \\make('none');
            \\make('undefined', () => {});
            \\make('number', () => 1);
            \\make('object', () => ({}));
            \\make('promise', () => Promise.resolve());
            \\make('thenable', () => ({ then(r) { log.push('then'); r(); } }));
            \\make('later', () => Promise.resolve().then(() => {}));
            \\make('rejected', () => Promise.reject(1));
            \\turn('b', 8);
            ,
            .expected = "a8,then,b8,a7,b7,a6,b6,a5,none 1,undefined 1,number 1,object 1,thenable 1,b5,a4,promise 1,later 1,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a promise start() returned settles after the constructor",
            .source =
            \\let go; const t = new TransformStream({ start: () => new Promise((r) => { go = r; }), transform(c, k) { log.push('t' + c); k.enqueue(c); } });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('r', r.read());
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 7), go(), turn('b', 7));
            \\later(4);
            ,
            .expected = "a7,b7,a6,b6,a5,b5,a4,t1,b4,a3,r 1,b3,a2,b2,a1,b1,w1",
        },
        .{
            .name = "start() returns a promise that rejects later",
            .source =
            \\let stop; const t = new TransformStream({ start: () => new Promise((_, no) => { stop = no; }) });
            \\const w = t.writable.getWriter(), r = t.readable.getReader();
            \\told('w1', w.write(1)); told('r', r.read()); told('closed', w.closed); told('ended', r.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 6), stop(new RangeError('x')), turn('b', 6));
            \\later(4);
            ,
            .expected = "a6,b6,a5,b5,a4,b4,a3,w1! RangeError,closed! RangeError,ended! RangeError,r! RangeError,b3,a2,b2,a1,b1",
        },
        .{
            .name = "start() terminates or errors its own stream",
            .source =
            \\turn('a', 6);
            \\for (const [name, start] of [['terminated', (k) => k.terminate()], ['errored', (k) => k.error(new RangeError('x'))]]) {
            \\  const t = new TransformStream({ start });
            \\  told(name + ' writable', t.writable.getWriter().closed); told(name + ' readable', t.readable.getReader().closed);
            \\}
            \\turn('b', 6);
            ,
            .expected = "a6,terminated readable,errored readable! RangeError,b6,a5,b5,a4,b4,a3,terminated writable! TypeError,errored writable! RangeError,b3,a2,b2,a1,b1",
        },
    });
}
