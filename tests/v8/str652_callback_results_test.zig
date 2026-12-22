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
        , .expected = "?" },
        .{ .name = "a byte stream's", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { try { told(name, new ReadableStream({ type: 'bytes', start: result, pull() { log.push(name); } }, { highWaterMark: 1 }).getReader().closed); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 6);
        , .expected = "?" },
        .{ .name = "a writable's, written once it has started", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { try { told(name, new WritableStream({ start: result, write() { log.push(name); } }).getWriter().write(1)); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 6);
        , .expected = "?" },
        .{ .name = "a transform's", .source = "turn('a', 8);" ++ kinds ++
            \\kinds((name, result) => { try { const t = new TransformStream({ start: result, transform() { log.push(name); } }, undefined, { highWaterMark: 1 }); told(name, t.writable.getWriter().write(1)); } catch (e) { log.push(name + ' threw ' + e); } });
            \\turn('b', 8);
        , .expected = "?" },
    });
}

test "the turns of what pull() and cancel() returned" {
    try expectLogs(&.{
        .{ .name = "pull(): pulled again once it has settled", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { let n = 0; told(name, new ReadableStream({ pull(c) { log.push(name + n); if (n++) return; c.enqueue(1); return result(); } }, { highWaterMark: 9 }).getReader().closed); });
            \\turn('b', 6);
        , .expected = "?" },
        .{ .name = "a byte stream's pull()", .source = "turn('a', 6);" ++ kinds ++
            \\kinds((name, result) => { let n = 0; told(name, new ReadableStream({ type: 'bytes', pull(c) { log.push(name + n); if (n++) return; c.enqueue(new Uint8Array(1)); return result(); } }, { highWaterMark: 9 }).getReader().closed); });
            \\turn('b', 6);
        , .expected = "?" },
        .{ .name = "cancel()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new ReadableStream({ cancel: result }).cancel()));
            \\turn('b', 7);
        , .expected = "?" },
        .{ .name = "a byte stream's cancel()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new ReadableStream({ type: 'bytes', cancel: result }).cancel()));
            \\turn('b', 7);
        , .expected = "?" },
    });
}

test "the turns of what write(), close() and abort() returned" {
    try expectLogs(&.{
        .{ .name = "write()", .source = "turn('a', 8);" ++ kinds ++
            \\kinds((name, result) => { const w = new WritableStream({ write(n) { log.push(name + n); if (n) return; return result(); } }).getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); });
            \\turn('b', 8);
        , .expected = "?" },
        .{ .name = "close()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new WritableStream({ close: result }).close()));
            \\turn('b', 7);
        , .expected = "?" },
        .{ .name = "abort()", .source = "turn('a', 7);" ++ kinds ++
            \\kinds((name, result) => told(name, new WritableStream({ abort: result }).abort('why')));
            \\turn('b', 7);
        , .expected = "?" },
    });
}

test "the turns of what transform(), flush() and a transform's cancel() returned" {
    try expectLogs(&.{
        .{ .name = "transform()", .source = "turn('a', 10);" ++ kinds ++
            \\kinds((name, result) => { const w = new TransformStream({ transform(n) { log.push(name + n); if (n) return; return result(); } }, undefined, { highWaterMark: 1 }).writable.getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); });
            \\turn('b', 10);
        , .expected = "?" },
        .{ .name = "transform() of a write that waited for room", .source = "turn('a', 12);" ++ kinds ++
            \\kinds((name, result) => { const t = new TransformStream({ transform(n) { log.push(name + n); if (n) return; return result(); } }), w = t.writable.getWriter(); told(name + ' w0', w.write(0)); told(name + ' w1', w.write(1)); told(name + ' r', t.readable.getReader().read()); });
            \\turn('b', 12);
        , .expected = "?" },
        .{ .name = "flush()", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => { const t = new TransformStream({ flush: result }); told(name, t.writable.close()); told(name + ' r', t.readable.getReader().read()); });
            \\turn('b', 9);
        , .expected = "?" },
        .{ .name = "cancel(), by the readable side", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => told(name, new TransformStream({ cancel: result }).readable.cancel('why')));
            \\turn('b', 9);
        , .expected = "?" },
        .{ .name = "cancel(), by an abort of the writable side", .source = "turn('a', 9);" ++ kinds ++
            \\kinds((name, result) => told(name, new TransformStream({ cancel: result }).writable.abort('why')));
            \\turn('b', 9);
        , .expected = "?" },
    });
}
