//! How a stream's controller keeps the functions script gave it, and the
//! `this` they are called with (lane str652, GitHub #652, round 3).
//!
//! An underlying source's pull() and cancel(), a sink's write(), close() and
//! abort(), a transformer's transform(), flush() and cancel() and a strategy's
//! size() live as long as their controller does (Streams' [[pullAlgorithm]]
//! and the rest close over them), and no longer than ClearAlgorithms. They were
//! private properties of the controller's wrapper: reading one back for a call
//! looked the property up and made a handle, twice for each chunk. They are
//! traced holds in the algorithm's own memory, as the chunks in the queue are:
//! a call borrows them.
//!
//! The first test counts those property reads and fails without the change; the
//! others pin what the holds must keep doing, and pass with and without it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const collect = @import("collect_now.zig");
const protocol = @import("engine");
const v8 = @import("v8");

fn slotReads() u64 {
    return v8.protocol_agents.readPathCountsOfCurrent().traced_value_direct_reads;
}

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "calling a stream's functions reads none of them back off a private property" {
    if (builtin.mode != .debug) return error.SkipZigTest; // the counter is Debug's
    const cases = [_]struct { name: []const u8, script: []const u8 }{
        .{ .name = "pull()", .script = "new ReadableStream({ pull(c) { calls++; c.enqueue(1); } }, { highWaterMark: 100 }); 'ok'" },
        .{ .name = "a byte source's pull()", .script = "new ReadableStream({ type: 'bytes', pull(c) { calls++; c.enqueue(new Uint8Array(1)); } }, { highWaterMark: 100 }); 'ok'" },
        .{ .name = "a readable's size()", .script = "new ReadableStream({ start(c) { for (let i = 0; i < 100; i++) c.enqueue(i); } }, { size() { calls++; return 1; } }); 'ok'" },
        .{ .name = "write()", .script = "{ const w = new WritableStream({ write() { calls++; } }).getWriter(); for (let i = 0; i < 100; i++) w.write(i); } 'ok'" },
        .{ .name = "a writable's size()", .script = "{ const w = new WritableStream({}, { size() { calls++; return 1; } }).getWriter(); for (let i = 0; i < 100; i++) w.write(i); } 'ok'" },
        .{ .name = "transform()", .script = "{ const w = new TransformStream({ transform() { calls++; } }).writable.getWriter(); for (let i = 0; i < 100; i++) w.write(i); } 'ok'" },
    };
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (cases) |case| {
        try rounds_lib.expectEval(page.realm, "globalThis.calls = 0; 'ok'", "ok");
        const before = slotReads();
        try rounds_lib.expectEval(page.realm, case.script, "ok");
        try turns(&page);
        const reads = slotReads() - before;
        const calls = try rounds_lib.evalOwned(page.realm, "String(calls)");
        defer testing.allocator.free(calls);
        // A transform stream's writable waits for its readable to be read.
        if (std.mem.eql(u8, case.name, "transform()")) {
            if (std.mem.eql(u8, calls, "0")) wrong = true;
        } else if (!std.mem.eql(u8, calls, "100")) wrong = true;
        if (reads != 0) wrong = true;
        if (wrong) std.debug.print("{s}: called {s} times, {d} properties read\n", .{ case.name, calls, reads });
    }
    if (wrong) return error.PropertiesRead;
}

test "only the controller keeps a stream's functions: they run, with their this, after collections" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    // Script keeps the streams alone; every function and its object is
    // reachable through the stream's controller and nothing else.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = [];
        \\globalThis.reader = new ReadableStream({ tag: 'source', pull(c) { c.enqueue(this.tag); c.enqueue('sized'); }, cancel(r) { log.push(this.tag + ' cancel ' + r); } }, { highWaterMark: 0, size() { log.push('size'); return 1; } }).getReader();
        \\globalThis.bytes = new ReadableStream({ type: 'bytes', tag: 'bytes', pull(c) { log.push(this.tag); c.enqueue(new Uint8Array(1)); }, cancel(r) { log.push(this.tag + ' cancel ' + r); } }).getReader();
        \\globalThis.writer = new WritableStream({ tag: 'sink', write(chunk) { log.push(this.tag + ' ' + chunk); }, close() { log.push(this.tag + ' close'); } }, { size() { log.push('wsize'); return 1; } }).getWriter();
        \\globalThis.aborted = new WritableStream({ tag: 'sink2', abort(r) { log.push(this.tag + ' abort ' + r); } }).getWriter();
        \\globalThis.t = new TransformStream({ tag: 'transformer', transform(chunk, c) { c.enqueue(this.tag + ' ' + chunk); }, flush(c) { c.enqueue(this.tag + ' flush'); } });
        \\globalThis.t2 = new TransformStream({ tag: 'transformer2', cancel(r) { log.push(this.tag + ' cancel ' + r); } });
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); collectNow(); 'ok'", "ok");
    try rounds_lib.expectEval(page.realm,
        \\reader.read().then(({ value }) => { log.push(value); collectNow(); reader.cancel('a'); });
        \\bytes.read().then(() => { collectNow(); bytes.cancel('b'); });
        \\writer.write('x'); writer.close();
        \\aborted.abort('c');
        \\{ const w = t.writable.getWriter(), r = t.readable.getReader(); w.write('y'); w.close(); r.read().then(({ value }) => { log.push(value); collectNow(); return r.read(); }).then(({ value }) => log.push(value)); }
        \\t2.readable.cancel('d');
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.sort().join(', ')", "bytes, bytes cancel b, sink close, sink x, sink2 abort c, size, source, source cancel a, transformer flush, transformer y, transformer2 cancel d, wsize");
}

test "a stream that is done lets its functions go, while script keeps the stream" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.refs = {}; globalThis.kept = [];
        \\const watched = (name, object) => { refs[name] = new WeakRef(object); return object; };
        \\{ let c; kept.push(new ReadableStream(watched('closed', { start(k) { c = k; }, pull() {}, cancel() {} }), watched('strategy', { size: watched('size', () => 1) }))); c.close(); }
        \\{ let c; kept.push(new ReadableStream(watched('errored', { start(k) { c = k; }, pull() {} }))); c.error(1); }
        \\{ const s = new ReadableStream(watched('cancelled', { pull() {} })); kept.push(s); s.cancel(); }
        \\{ let c; kept.push(new ReadableStream(watched('bytes', { type: 'bytes', start(k) { c = k; }, pull() {} }))); c.close(); }
        \\{ const w = new WritableStream(watched('sink', { write() {}, close() {} }), { size: watched('wsize', () => 1) }).getWriter(); kept.push(w); w.write(1); w.close(); }
        \\{ const t = new TransformStream(watched('transformer', { transform() {}, flush() {} })); kept.push(t); t.readable.cancel(); }
        \\kept.push(new ReadableStream(watched('open', { pull() {} }), { highWaterMark: 0 }));
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); collectNow(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); Object.keys(refs).filter((name) => refs[name].deref()).join(' ')", "open");
}

test "a function that ends its own stream goes on with its this, though a collection comes at once" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = [];
        \\new ReadableStream({ tag: 'pull', pull(c) { c.close(); collectNow(); log.push(this.tag); } });
        \\new ReadableStream({ tag: 'bytes', type: 'bytes', pull(c) { c.error(1); collectNow(); log.push(this.tag); } }, { highWaterMark: 1 });
        \\new ReadableStream({ start(c) { globalThis.sized = c; } }, { size(chunk) { sized.error(1); collectNow(); log.push('size ' + chunk); return 1; } });
        \\try { sized.enqueue('x'); } catch {}
        \\new WritableStream({ tag: 'write', write(chunk, c) { c.error(1); collectNow(); log.push(this.tag); } }).getWriter().write(1).catch(() => {});
        \\{ const t = new TransformStream({ tag: 'transform', transform(chunk, c) { c.terminate(); collectNow(); log.push(this.tag); } }); t.readable.getReader().read(); t.writable.getWriter().write(1).catch(() => {}); }
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.sort().join(', ')", "bytes, pull, size x, transform, write");
}
