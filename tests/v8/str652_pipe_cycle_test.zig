//! A pipe nobody can reach goes: both streams, its reader and its writer (GitHub #652). So does a body that is read, `text()` on a stream
//! nobody can reach, and what it was read for.
//!
//! `src.pipeTo(dest)` and `src.pipeThrough(transform)` run on their own: script needs to keep neither stream. What moves them is a source's
//! producer or a promise its sink returned, so once nobody can reach those the pipe is over for good. Its members are linked, as Blink's
//! PipeToEngine traces its own (core/streams/pipe_to_engine.h) - Chrome 160 keeps a dropped pipe all the same. A pipe that holds its four
//! objects by handles of its own keeps them, and all their frames reach, for its realm's life.
//!
//! The first test counts them. The others pin the other side: a pipe whose streams script has dropped still carries every chunk to the end,
//! whenever the collector runs, and its signal, its source's producer and its sink's promise each keep it.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "a pipe nobody can reach goes" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-pipe-cycle.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    var held = false;
    for ([_]struct { []const u8, []const u8, usize }{
        .{ "pipeTo()", "new ReadableStream().pipeTo(new WritableStream());", 6 },
        .{ "pipeTo() awaited", "const source = new ReadableStream(); source.pipeTo(new WritableStream()).then(() => source);", 6 },
        .{ "a chunk written", "new ReadableStream({ start(c) { c.enqueue(1); } }).pipeTo(new WritableStream());", 6 },
        .{ "a write that never ends", "new ReadableStream({ start(c) { c.enqueue(1); c.enqueue(2); } }).pipeTo(new WritableStream({ write() { return new Promise(() => {}); } }));", 6 },
        .{ "a close behind a write that never ends", "new ReadableStream({ start(c) { c.enqueue(1); c.close(); } }).pipeTo(new WritableStream({ write() { return new Promise(() => {}); } }));", 6 },
        .{ "a cancel() that never ends", "const dest = new WritableStream({ start(c) { c.error('no'); } }); new ReadableStream({ cancel() { return new Promise(() => {}); } }).pipeTo(dest).catch(() => dest);", 6 },
        .{ "a signal nobody can abort", "new ReadableStream().pipeTo(new WritableStream(), { signal: new AbortController().signal });", 8 },
        .{ "an abort whose actions never end", "const never = () => new Promise(() => {}); const a = new AbortController(); new ReadableStream({ cancel: never }).pipeTo(new WritableStream({ abort: never }), { signal: a.signal }).catch(() => a); a.abort();", 8 },
        .{ "a close that never ends, whose signal script keeps", "globalThis.keep ??= new AbortController(); new ReadableStream({ start(c) { c.close(); } }).pipeTo(new WritableStream({ close() { return new Promise(() => {}); } }), { signal: keep.signal });", 6 },
        .{ "pipeThrough()", "new ReadableStream().pipeThrough(new TransformStream());", 10 },
        .{ "pipeThrough() read", "const out = new ReadableStream().pipeThrough(new TransformStream()).pipeThrough(new TransformStream()).getReader(); out.read().then(() => out);", 19 },
        .{ "a response's body piped", "new Response(new ReadableStream()).body.pipeTo(new WritableStream());", 7 },
        .{ "a response's body read", "new Response(new ReadableStream()).text();", 4 },
        .{ "a response's body read, and awaited", "const source = new ReadableStream({ type: 'bytes' }); new Response(source).bytes().then(() => source);", 4 },
        .{ "a response's body read with a clone's", "const r = new Response(new ReadableStream()); r.clone().text(); r.text().then(() => r);", 11 },
        .{ "a request's body read", "new Request('https://a.test', { method: 'POST', body: new ReadableStream(), duplex: 'half' }).arrayBuffer();", 4 },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 300; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        if (!try collect_now.expectCollectedLater(&page, case[0], source, 300 * case[2])) held = true;
    }
    if (held) return error.HeldForGood;
}

test "a pipe script has dropped carries every chunk, whenever the collector runs" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-pipe-kept.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = {};
        \\{ // Nothing but the promises of its own members: every step collects.
        \\  let n = 0; let through = 0;
        \\  new ReadableStream({ pull(c) { collectNow(); if (++n > 3) c.close(); else c.enqueue(n); } })
        \\    .pipeThrough(new TransformStream({ transform(x, c) { collectNow(); c.enqueue(x * 10); } }))
        \\    .pipeTo(new WritableStream({ write(x) { collectNow(); through += x; }, close() { log.push('closed with ' + through); } }))
        \\    .then(() => log.push('piped'));
        \\}
        \\{ // Script keeps the source's controller.
        \\  new ReadableStream({ start(c) { kept.source = c; } }).pipeTo(new WritableStream({ write(x) { log.push('source ' + x); }, abort(e) { log.push('source aborted ' + e); } })).catch((e) => log.push('source failed ' + e));
        \\}
        \\{ // Script keeps what ends the sink's write.
        \\  new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); c.close(); } }).pipeTo(new WritableStream({ write(x) { log.push('sink ' + x); return new Promise((r) => { kept.wrote = r; }); } })).then(() => log.push('sink done'));
        \\}
        \\{ // Script keeps the signal's controller.
        \\  kept.abort = new AbortController();
        \\  new ReadableStream({ cancel(e) { log.push('signal canceled ' + e); } }).pipeTo(new WritableStream({ abort(e) { log.push('signal aborted ' + e); } }), { signal: kept.abort.signal }).catch((e) => log.push('signal failed ' + e));
        \\}
        \\{ // Script keeps the body's producer, and the method its response.
        \\  new Response(new ReadableStream({ start(c) { kept.body = c; } }), { headers: { 'content-type': 'text/a' } }).blob().then((b) => log.push('body of ' + b.size + ', ' + b.type));
        \\}
        \\{ // Script keeps what settles the iterator's next().
        \\  ReadableStream.from({ [Symbol.asyncIterator]: () => ({ next: () => new Promise((resolve) => { kept.next = (value) => resolve({ value, done: value === undefined }); }) }) })
        \\    .pipeTo(new WritableStream({ write(x) { log.push('next ' + x); } })).then(() => log.push('no next'));
        \\}
        \\{ // Script keeps the sink's controller.
        \\  new ReadableStream({ cancel(e) { log.push('dest canceled ' + e); } }).pipeTo(new WritableStream({ start(c) { kept.dest = c; } })).catch((e) => log.push('dest failed ' + e));
        \\}
        \\'ok'
    , "ok");
    for (0..4) |_| try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.splice(0).join()", "sink a,closed with 60,piped");
    for ([_]struct { []const u8, []const u8 }{
        .{ "kept.source.enqueue(1); collectNow(); kept.source.enqueue(2);", "source 1,source 2" },
        .{ "kept.source.error('e1');", "source aborted e1,source failed e1" },
        .{ "kept.wrote();", "sink b" },
        .{ "kept.wrote();", "sink done" },
        .{ "kept.abort.abort('e2');", "signal aborted e2,signal canceled e2,signal failed e2" },
        .{ "kept.dest.error('e3');", "dest canceled e3,dest failed e3" },
        .{ "kept.body.enqueue(new Uint8Array([104])); collectNow(); kept.body.enqueue(new Uint8Array([105]));", "" },
        .{ "kept.body.close(); kept.body = null;", "body of 2, text/a" },
        .{ "kept.next('a');", "next a" },
        .{ "kept.next('b');", "next b" },
        .{ "kept.next();", "no next" },
    }) |step| {
        const source = try std.fmt.allocPrint(testing.allocator, "collectNow(); {s} collectNow(); 'ok'", .{step[0]});
        defer testing.allocator.free(source);
        try rounds_lib.expectEval(page.realm, source, "ok");
        for (0..2) |_| {
            try turns(&page);
            try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
        }
        rounds_lib.expectEval(page.realm, "log.splice(0).join()", step[1]) catch |err| {
            std.debug.print("after {s}\n", .{step[0]});
            return err;
        };
    }
}
