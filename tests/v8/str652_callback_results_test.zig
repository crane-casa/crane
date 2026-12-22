//! What a stream does with what script's own functions return (lane str652,
//! GitHub #652, round 3): start(), pull(), cancel(), write(), close(), abort(),
//! transform() and flush(), each returning nothing, a value, a promise, an
//! object with a `then`, or throwing.
//!
//! Every one but start() is a callback returning a promise: WebIDL 3.2.24
//! converts what it returns to "a new promise resolved with" it, and Streams
//! reacts to that. Script can tell which microtask the stream's next step runs
//! in, when `then` is read of the returned object, and that it is read once. A
//! promise need not be made for a result that is no object; the logs are the
//! ones of a promise for each, recorded before that.

const expectLogs = @import("turn_logs.zig").expect;

/// `kinds(run)` calls `run(name, result)` for each kind of result, the function
/// making it: `result()` returns it, or throws.
const kinds =
    \\const kinds = (run) => {
    \\  run('none', () => {}); run('value', () => 1); run('object', () => ({}));
    \\  run('promise', () => Promise.resolve()); run('later', () => Promise.resolve().then(() => {}));
    \\  run('thenable', () => ({ get then() { log.push('get then'); return (yes) => { log.push('then'); yes(); }; } }));
    \\  run('unthenable', () => ({ get then() { log.push('no then'); throw 'x'; } }));
    \\  run('throws', () => { throw 'x'; }); run('rejected', () => Promise.reject('x'));
    \\};
;

test "the turns of what start() returned" {
    try expectLogs(&.{
        .{ .name = "a readable's, pulled once it has started", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { try { told(name, new ReadableStream({ start: result, pull() { log.push(name); } }).getReader().closed); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 6);
        , .expected = "get then,no then,throws threw x,a6,none,value,object,then,b6,a5,thenable,unthenable! x,b5,a4,promise,later,b4,a3,rejected! x,b3,a2,b2,a1,b1" },
        .{ .name = "a byte stream's", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { try { told(name, new ReadableStream({ type: 'bytes', start: result, pull() { log.push(name); } }, { highWaterMark: 1 }).getReader().closed); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 6);
        , .expected = "get then,no then,throws threw x,a6,none,value,object,then,b6,a5,thenable,unthenable! x,b5,a4,promise,later,b4,a3,rejected! x,b3,a2,b2,a1,b1" },
        .{ .name = "a writable's, written once it has started", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { try { told(name, new WritableStream({ start: result, write() { log.push(name); } }).getWriter().write(1)); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 6);
        , .expected = "get then,no then,throws threw x,a6,none,value,object,then,b6,a5,thenable,unthenable! x,b5,a4,none,value,object,promise,later,b4,a3,thenable,rejected! x,b3,a2,promise,later,b2,a1,b1" },
        .{ .name = "a transform's", .source = "turn('a', 8);" ++ kinds ++
            \\kinds((name, result) => { try { const t = new TransformStream({ start: result, transform() { log.push(name); } }, undefined, { highWaterMark: 1 }); told(name, t.writable.getWriter().write(1)); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 8);
        , .expected = "get then,no then,throws threw x,a8,then,b8,a7,b7,a6,b6,a5,none,value,object,thenable,unthenable! x,b5,a4,promise,later,rejected! x,b4,a3,b3,a2,b2,a1,none,value,object,thenable,b1,promise,later" },
    });
}

test "the turns of what pull() and cancel() returned" {
    try expectLogs(&.{
        .{ .name = "pull(): pulled again once it has settled", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { let n = 0; told(name, new ReadableStream({ pull(c) { log.push(name + n); if (n++) return; c.enqueue(1); return result(); } }, { highWaterMark: 9 }).getReader().closed); });
            \\turn('b', 6);
        , .expected = "a6,none0,value0,object0,promise0,later0,thenable0,get then,unthenable0,no then,throws0,rejected0,b6,a5,none1,value1,object1,then,b5,a4,thenable1,unthenable! x,throws! x,b4,a3,promise1,later1,b3,a2,rejected! x,b2,a1,b1" },
        .{ .name = "a byte stream's pull()", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { let n = 0; told(name, new ReadableStream({ type: 'bytes', pull(c) { log.push(name + n); if (n++) return; c.enqueue(new Uint8Array(1)); return result(); } }, { highWaterMark: 9 }).getReader().closed); });
            \\turn('b', 6);
        , .expected = "a6,none0,value0,object0,promise0,later0,thenable0,get then,unthenable0,no then,throws0,rejected0,b6,a5,none1,value1,object1,then,b5,a4,thenable1,unthenable! x,throws! x,b4,a3,promise1,later1,b3,a2,rejected! x,b2,a1,b1" },
        .{ .name = "cancel()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new ReadableStream({ cancel: result }).cancel()));
            \\turn('b', 7);
        , .expected = "get then,no then,a7,then,b7,a6,none,value,object,unthenable! x,throws! x,b6,a5,thenable,b5,a4,promise,later,rejected! x,b4,a3,b3,a2,b2,a1,b1" },
        .{ .name = "a byte stream's cancel()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new ReadableStream({ type: 'bytes', cancel: result }).cancel()));
            \\turn('b', 7);
        , .expected = "get then,no then,a7,then,b7,a6,none,value,object,unthenable! x,throws! x,b6,a5,thenable,b5,a4,promise,later,rejected! x,b4,a3,b3,a2,b2,a1,b1" },
    });
}

test "the turns of what write(), close() and abort() returned" {
    try expectLogs(&.{
        .{ .name = "write()", .source = "turn('a', 8);" ++ kinds ++
            \\kinds((name, result) => { const w = new WritableStream({ write(n) { log.push(name + n); if (n) return; return result(); } }).getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); });
            \\turn('b', 8);
        , .expected = "a8,none0,value0,object0,promise0,later0,thenable0,get then,unthenable0,no then,throws0,rejected0,b8,a7,none1,value1,object1,then,b7,a6,none w0,value w0,object w0,thenable1,unthenable w0! x,unthenable w1! x,throws w0! x,throws w1! x,b6,a5,none w1,value w1,object w1,promise1,later1,thenable w0,b5,a4,promise w0,later w0,thenable w1,rejected w0! x,rejected w1! x,b4,a3,promise w1,later w1,b3,a2,b2,a1,b1" },
        .{ .name = "close()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new WritableStream({ close: result }).close()));
            \\turn('b', 7);
        , .expected = "a7,get then,no then,b7,a6,then,b6,a5,none,value,object,unthenable! x,throws! x,b5,a4,thenable,b4,a3,promise,later,rejected! x,b3,a2,b2,a1,b1" },
        .{ .name = "abort()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new WritableStream({ abort: result }).abort('why')));
            \\turn('b', 7);
        , .expected = "a7,get then,no then,b7,a6,then,b6,a5,none,value,object,unthenable! x,throws! x,b5,a4,thenable,b4,a3,promise,later,rejected! x,b3,a2,b2,a1,b1" },
    });
}

test "the turns of what transform(), flush() and a transform's cancel() returned" {
    try expectLogs(&.{
        .{ .name = "transform()", .source = "turn('a', 10);" ++ kinds ++
            \\kinds((name, result) => { const w = new TransformStream({ transform(n) { log.push(name + n); if (n) return; return result(); } }, undefined, { highWaterMark: 1 }).writable.getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); });
            \\turn('b', 10);
        , .expected = "a10,b10,a9,b9,a8,b8,a7,none0,value0,object0,promise0,later0,thenable0,get then,unthenable0,no then,throws0,rejected0,b7,a6,then,b6,a5,b5,a4,none1,value1,object1,b4,a3,none w0,value w0,object w0,thenable1,unthenable w0! x,unthenable w1! x,throws w0! x,throws w1! x,b3,a2,promise1,later1,thenable w0,b2,a1,none w1,value w1,object w1,promise w0,later w0,rejected w0! x,rejected w1! x,b1,thenable w1,promise w1,later w1" },
        .{ .name = "transform() of a write that waited for room", .source = "turn('a', 12);" ++ kinds ++
            \\kinds((name, result) => { const t = new TransformStream({ transform(n) { log.push(name + n); if (n) return; return result(); } }), w = t.writable.getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); told(name + ' r', t.readable.getReader().read()); });
            \\turn('b', 12);
        , .expected = "a12,b12,a11,b11,a10,b10,a9,none0,value0,object0,promise0,later0,thenable0,get then,unthenable0,no then,throws0,rejected0,b9,a8,then,b8,a7,unthenable r! x,throws r! x,b7,a6,none1,value1,object1,b6,a5,none w0,value w0,object w0,thenable1,unthenable w0! x,unthenable w1! x,throws w0! x,throws w1! x,rejected r! x,b5,a4,promise1,later1,thenable w0,b4,a3,none w1,value w1,object w1,promise w0,later w0,rejected w0! x,rejected w1! x,b3,a2,thenable w1,b2,a1,promise w1,later w1,b1" },
        .{ .name = "flush()", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => { const t = new TransformStream({ flush: result }); told(name, t.writable.close()); told(name + ' r', t.readable.getReader().read()); });
            \\turn('b', 9);
        , .expected = "a9,b9,a8,b8,a7,get then,no then,b7,a6,then,b6,a5,none r end,value r end,object r end,unthenable r! x,throws r! x,b5,a4,none,value,object,thenable r end,unthenable! x,throws! x,b4,a3,promise r end,later r end,thenable,rejected r! x,b3,a2,promise,later,rejected! x,b2,a1,b1" },
        .{ .name = "cancel(), by the readable side", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => told(name, new TransformStream({ cancel: result }).readable.cancel('why')));
            \\turn('b', 9);
        , .expected = "get then,no then,a9,then,b9,a8,b8,a7,none,value,object,unthenable! x,throws! x,b7,a6,thenable,b6,a5,promise,later,rejected! x,b5,a4,b4,a3,b3,a2,b2,a1,b1" },
        .{ .name = "cancel(), by an abort of the writable side", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => told(name, new TransformStream({ cancel: result }).writable.abort('why')));
            \\turn('b', 9);
        , .expected = "a9,b9,a8,b8,a7,get then,no then,b7,a6,then,b6,a5,b5,a4,none,value,object,unthenable! x,throws! x,b4,a3,thenable,b3,a2,promise,later,rejected! x,b2,a1,b1" },
    });
}
