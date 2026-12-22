//! A loop nothing can end any more goes with its stream (lane str652, GitHub
//! #652).
//!
//! `for await (const chunk of stream)` waits in its iterator's next(): the
//! promise it waits for is the stream's reader's, in [[readRequests]]; the
//! loop is a reaction of that promise and has the iterator; the iterator has
//! the reader (Streams 4.2.5). Those are links between objects of one heap in
//! the browsers (Blink's ReadableStream::IterationSource traces reader_,
//! core/streams/readable_stream.cc), so once script has let go of the stream
//! and of whatever could enqueue into it, all of them go. An iterator that
//! holds its reader by a handle of its own is a root instead: every loop left
//! waiting keeps its stream, and all its frames reach, for the realm's life.
//!
//! The first test counts them. The second pins the other side: the iterator
//! alone keeps its stream, and the stream's controller alone the loop.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "an iterator left waiting goes with its stream" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-iterator-cycle.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    var held = false;
    for ([_]struct { []const u8, []const u8 }{
        .{ "next()", "const it = new ReadableStream().values(); it.next().then(() => it);" },
        .{ "two calls of next()", "const it = new ReadableStream().values({ preventCancel: true }); it.next().then(() => it); it.next();" },
        .{ "for await", "(async () => { const big = new Array(100); for await (const chunk of new ReadableStream()) big.push(chunk); })();" },
        .{ "for await over a stream that gave a chunk", "(async () => { for await (const chunk of new ReadableStream({ start(c) { c.enqueue(1); } })); })();" },
        .{ "return() after next()", "const it = new ReadableStream({ cancel() { return new Promise(() => {}); } }).values(); it.next(); it.return('done').then(() => it);" },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 500; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        // A stream, its controller and its reader.
        if (!try collect_now.expectCollectedLater(&page, case[0], source, 1500)) held = true;
    }
    if (held) return error.LeftWaitingForGood;
}

test "an iterator alone keeps its stream, and a stream's controller alone the loop over it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-iterator-kept.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = {};
        \\kept.it = new ReadableStream({ n: 0, pull(c) { c.enqueue(this.n++); if (this.n === 3) c.close(); } }, { highWaterMark: 0 }).values();
        \\(async () => { for await (const chunk of new ReadableStream({ start(c) { kept.c = c; } })) { log.push('loop ' + chunk); collectNow(); } log.push('loop ended'); })();
        \\collectNow(); 'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); kept.it.next().then((r) => log.push('next ' + r.value + ' ' + r.done)); kept.c.enqueue('a'); collectNow(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); kept.c.enqueue('b'); kept.c.close(); (async () => { for await (const n of kept.it) { collectNow(); log.push('rest ' + n); } })(); collectNow(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); log.filter((l) => l.startsWith('loop')).join() + ' ' + log.filter((l) => !l.startsWith('loop')).join()", "loop a,loop b,loop ended next 0 false,rest 1,rest 2");
    // Done, each lets its stream go, though script keeps the iterator and the controller.
    try rounds_lib.expectEval(page.realm, "kept.it.next().then((r) => log.push('after ' + r.done)); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "log.at(-1)", "after true");
}
