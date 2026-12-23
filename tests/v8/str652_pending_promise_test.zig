//! A stream whose algorithm returned a promise that nobody can settle goes when nobody can reach the stream (GitHub #652).
//!
//! `pull() { return new Promise((r) => { this.go = r; }); }`: the stream waits for the promise, and what could settle it is the stream's own
//! source. In the browsers the wait is a link of the promise's own - its reaction traces the controller (Blink's ThenCallable, core/streams/
//! readable_stream_default_controller.cc) - so a page that lets go of the stream lets go of all of them. A reaction that holds the controller by a
//! handle of its own is a root instead: each such stream stays for its realm's life.
//!
//! The first test counts them, a case for every algorithm. The second pins the other side: the promise alone keeps the stream, and its settling
//! still takes the steps.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

test "a stream that waits for a promise nobody can settle goes with it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-pending-promise.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    // `never` is a new promise that only the source or the sink itself could settle, and that has the stream.
    try rounds_lib.expectEval(page.realm, "globalThis.never = (own) => new Promise((resolve) => { own.settle = resolve; }); 'ok'", "ok");
    var held = false;
    for ([_]struct { []const u8, []const u8, usize }{
        .{ "start()", "const own = {}; own.stream = new ReadableStream({ start() { return never(own); } });", 2 },
        .{ "pull()", "const own = {}; own.stream = new ReadableStream({ pull() { return never(own); } });", 2 },
        .{ "pull() of a byte stream", "const own = {}; own.stream = new ReadableStream({ type: 'bytes', pull() { return never(own); } }, { highWaterMark: 1 });", 2 },
        .{ "pull() after close()", "const own = {}; own.stream = new ReadableStream({ pull(c) { c.close(); return never(own); } });", 2 },
        .{ "a WritableStream's start()", "const own = {}; own.stream = new WritableStream({ start() { return never(own); } });", 2 },
        .{ "write()", "const own = {}; own.stream = new WritableStream({ write() { return never(own); } }); own.stream.getWriter().write(1);", 3 },
        .{ "a sink's close()", "const own = {}; own.stream = new WritableStream({ close() { return never(own); } }); own.stream.getWriter().close();", 3 },
        .{ "a TransformStream's start()", "const own = {}; own.stream = new TransformStream({ start() { return never(own); } });", 6 },
        .{ "transform()", "const own = {}; own.stream = new TransformStream({ transform() { return never(own); } }); own.stream.writable.getWriter().write(1); own.stream.readable.getReader().read();", 8 },
        .{ "an iterable's next()", "const own = {}; own.stream = ReadableStream.from({ [Symbol.asyncIterator]: () => ({ next: () => never(own) }) }); own.stream.getReader().read();", 3 },
        .{ "cancel()", "const own = {}; own.stream = new ReadableStream({ cancel() { return never(own); } }); own.stream.cancel().then(() => own);", 2 },
        .{ "abort()", "const own = {}; own.stream = new WritableStream({ abort() { return never(own); } }); own.stream.abort().then(() => own);", 2 },
        .{ "abort() behind a write", "const own = {}; own.stream = new WritableStream({ write() { return never(own); } }); const w = own.stream.getWriter(); w.write(1); w.abort().then(() => own);", 3 },
        .{ "flush()", "const own = {}; own.stream = new TransformStream({ flush() { return never(own); } }); own.stream.writable.getWriter().close(); own.stream.readable.getReader().read();", 8 },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 500; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        if (!try collect_now.expectCollectedLater(&page, case[0], source, 500 * case[2])) held = true;
    }
    if (held) return error.HeldForGood;
}

test "a promise a stream waits for keeps the stream, and its settling takes the steps" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-pending-kept.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    // Script keeps nothing but what settles each promise. A stream collected meanwhile would never pull, write or transform again.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.settle = {};
        \\const later = (name) => new Promise((resolve, reject) => { settle[name] = { resolve, reject }; });
        \\new ReadableStream({ start() { return later('start'); }, pull() { log.push('pulled after start'); } });
        \\new ReadableStream({ n: 0, pull(c) { log.push('pull ' + this.n++); return this.n === 1 ? later('pull') : undefined; } }, { highWaterMark: 1 }).getReader().read();
        \\{ const w = new WritableStream({ write(x) { log.push('write ' + x); return x === 1 ? later('write') : undefined; } }).getWriter(); w.write(1); w.write(2); }
        \\{ const t = new TransformStream({ transform(x) { log.push('transform ' + x); return x === 1 ? later('transform') : undefined; } }, { highWaterMark: 3 }, { highWaterMark: 3 }); const w = t.writable.getWriter(); w.write(1); w.write(2); }
        \\new WritableStream({ start() { return later('failed'); }, abort() { log.push('aborted'); } });
        \\new ReadableStream({ cancel() { return later('cancel'); } }).cancel().then((v) => log.push('cancelled ' + v));
        \\new ReadableStream({ cancel() { return later('uncancel'); } }).cancel().catch((e) => log.push('not cancelled ' + e));
        \\{ const w = new WritableStream({ abort() { return later('abort'); } }).getWriter(); w.closed.catch((e) => log.push('closed ' + e)); w.abort('reason').then((v) => log.push('aborted ' + v)); }
        \\'ok'
    , "ok");
    for (0..6) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "collectNow(); log.splice(0).join()", "pull 0,write 1,transform 1");
    for ([_]struct { []const u8, []const u8 }{
        .{ "settle.start.resolve()", "pulled after start" },
        .{ "settle.write.resolve()", "write 2" },
        .{ "settle.transform.resolve()", "transform 2" },
        .{ "settle.failed.reject(new Error('no'))", "" },
        // Pulled again only if asked to meanwhile: the read still waits, but nothing asked.
        .{ "settle.pull.resolve()", "" },
        .{ "settle.cancel.resolve(1)", "cancelled undefined" },
        .{ "settle.uncancel.reject('no')", "not cancelled no" },
        .{ "settle.abort.resolve(1)", "aborted undefined,closed reason" },
    }) |step| {
        const source = try std.fmt.allocPrint(testing.allocator, "collectNow(); {s}; collectNow(); 'ok'", .{step[0]});
        defer testing.allocator.free(source);
        try rounds_lib.expectEval(page.realm, source, "ok");
        for (0..6) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        rounds_lib.expectEval(page.realm, "log.splice(0).join()", step[1]) catch |err| {
            std.debug.print("after {s}\n", .{step[0]});
            return err;
        };
    }
}
