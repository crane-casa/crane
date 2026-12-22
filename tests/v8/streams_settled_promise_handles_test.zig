//! What a reader's [[closedPromise]] and a writer's [[closedPromise]] and
//! [[readyPromise]] keep in V8's handle tables for as long as their object
//! lives (streams_js.LazyPromise): nothing until script reads the attribute
//! (lane str652), and then one hold traced from the object, never a root,
//! pending or settled - of a pending one the capability that will settle it
//! (engine.keepPromiseCapabilityTraced: V8's resolver and promise are one
//! JSPromise), of a settled one the promise.
//!
//! Each was three Globals once - a resolver, a promise and a hold of its own -
//! and counted per promise per live stream (lane leakcheck1, 2026-11-03:
//! values() kept 4 handles a call); lanes rc10 and leak2 took the roots away.
//!
//! Each round keeps what it makes alive in `kept`: what a LIVE reader or
//! writer holds is the subject here. What a dropped one leaves once collected
//! - nothing - is streams_lifetime_test.zig's.

const std = @import("std");
const rounds_lib = @import("handle_rounds.zig");

const rounds = 100;

test "a reader and a writer keep a hold for each of their promises script has read, and nothing for the others" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://settled-promises.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "globalThis.kept = []; 'ok'", "ok");

    // Counted in bytes of V8's handle tables: a v8::Global is 32 of them, a
    // traced hold 16. The wrapper cache's reference to a reader's and a
    // writer's wrapper is a traced one: their edge to the stream is a field of
    // the wrapper (engine.TracedSlot.field), which leaves it unchanged to V8.
    // An edge kept by name changed it, and the cache held it by a weak Global
    // then (lane wrap1 b3).
    const hold: i64 = 16;
    const wrapper = hold;
    const closed_stream = "new ReadableStream({ start(c) { c.close(); } })";
    const cases = [_]struct { name: []const u8, without: []const u8, with: []const u8, holds: i64 }{
        .{ .name = "a reader of a closed stream", .without = closed_stream, .with = closed_stream ++ ".getReader()", .holds = 0 },
        .{ .name = "its closed read", .without = closed_stream, .with = "((r) => (r.closed, r.closed, r))(" ++ closed_stream ++ ".getReader())", .holds = 1 },
        .{ .name = "a pending closed read", .without = "new ReadableStream()", .with = "((r) => (r.closed, r.closed, r))(new ReadableStream().getReader())", .holds = 1 },
        // No backpressure: [[readyPromise]] resolved at once, [[closedPromise]]
        // pending (SetUpWritableStreamDefaultWriter steps 5.2 and 5.3).
        .{ .name = "a writer", .without = "new WritableStream()", .with = "new WritableStream().getWriter()", .holds = 0 },
        .{ .name = "a writer's closed and ready read", .without = "new WritableStream()", .with = "((w) => (w.closed, w.ready, w.ready, w))(new WritableStream().getWriter())", .holds = 2 },
    };
    var wrong = false;
    for (cases) |case| {
        var buffer: [256]u8 = undefined;
        const without = try rounds_lib.handleBytesPerRound(page.agent, page.realm, try std.fmt.bufPrint(&buffer, "kept.push({s}); 'ok'", .{case.without}), rounds);
        const with = try rounds_lib.handleBytesPerRound(page.agent, page.realm, try std.fmt.bufPrint(&buffer, "kept.push({s}); 'ok'", .{case.with}), rounds);
        const expected = wrapper + case.holds * hold;
        if (with - without == expected) continue;
        std.debug.print("{s}: {d} handle bytes kept a call, expected {d}\n", .{ case.name, with - without, expected });
        wrong = true;
    }
    if (wrong) return error.PromisesKept;
}
