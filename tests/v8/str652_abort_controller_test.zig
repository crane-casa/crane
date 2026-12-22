//! A writable stream's abort controller is made when it is first needed (lane
//! str652, GitHub #652).
//!
//! Streams 5.5.4 SetUpWritableStreamDefaultController step 6 sets
//! controller.[[abortController]] to a new AbortController. Two things ever
//! ask for it: the controller's `signal` attribute (5.4.3), and
//! WritableStreamAbort step 2, which signals abort on it. Nobody can tell
//! when it was made, so it is made for the first of those: an
//! AbortController, its AbortSignal and a wrapper for every writable stream -
//! every transform's writable side too - that a page never looks at.
//!
//! The first test counts the objects a stream makes and fails without the
//! change; the second pins what `signal` answers, whenever it is first read.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");

fn objectsMadeBy(page: *rounds_lib.Page, source: []const u8) !usize {
    const before = page.scope.slab.stats().currently_allocated;
    try rounds_lib.expectEval(page.realm, source, "ok");
    return page.scope.slab.stats().currently_allocated - before;
}

test "a writable stream makes itself and its controller" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-abort-controller.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "globalThis.kept = [new WritableStream()]; 'ok'", "ok");
    try testing.expectEqual(@as(usize, 20), try objectsMadeBy(&page, "for (let i = 0; i < 10; i++) kept.push(new WritableStream()); 'ok'"));
    // A transform: itself, its controller, two sides and theirs.
    try testing.expectEqual(@as(usize, 60), try objectsMadeBy(&page, "for (let i = 0; i < 10; i++) kept.push(new TransformStream()); 'ok'"));
    // Asked for, it is made: an AbortController and its signal.
    try testing.expectEqual(@as(usize, 4), try objectsMadeBy(&page, "kept.push(new WritableStream({ start(c) { kept.push(c.signal); } })); 'ok'"));
}

test "a controller's signal is one signal, and tells of an abort that came before it was read" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-abort-signal.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = [];
        \\let c1, c2, c3;
        \\// Read before the abort: the same signal, told in the call.
        \\const s1 = new WritableStream({ start(c) { c1 = c; } });
        \\const signal = c1.signal;
        \\signal.addEventListener('abort', () => told.push('told of ' + signal.reason));
        \\s1.abort('one');
        \\told.push(String([c1.signal === signal, signal.aborted, signal.reason, signal instanceof AbortSignal]));
        \\// First read after it.
        \\const s2 = new WritableStream({ start(c) { c2 = c; } });
        \\s2.abort('two');
        \\told.push(String([c2.signal.aborted, c2.signal.reason, c2.signal === c2.signal]));
        \\// First read in the sink's own abort().
        \\const s3 = new WritableStream({ start(c) { c3 = c; }, abort(reason) { told.push('sink ' + reason + ' ' + c3.signal.aborted + ' ' + c3.signal.reason); } });
        \\s3.abort('three');
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    // Never aborted, first read once the stream has closed; and errored.
    try rounds_lib.expectEval(page.realm,
        \\let c4, c5;
        \\new WritableStream({ start(c) { c4 = c; } }).getWriter().close();
        \\new WritableStream({ start(c) { c5 = c; } });
        \\c5.error('five');
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "told.push(String([c4.signal.aborted, c5.signal.aborted, c5.signal.reason])); told.join('\\n')",
        \\told of one
        \\true,true,one,true
        \\true,two,true
        \\sink three true three
        \\false,false,
    );
}
