//! What a pipe waits for is its own: no page can have the promise of a chunk that it wrote, nor its close's, nor a TransformStream's [[finishPromise]]. Each was
//! one of the engine's, with a reaction of the engine's to it.
//!
//! The first test counts them, and fails without the change. The other says in which order what a page sees of a pipe comes, and passes with and without it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const protocol = @import("engine");
const v8 = @import("v8");

fn made() u64 {
    return v8.protocol_agents.readPathCountsOfCurrent().promises_made;
}

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "a pipe makes no promise for a chunk or for its close, nor one that nobody gets" {
    if (builtin.mode != .debug) return error.SkipZigTest; // the counter is Debug's
    var page: rounds_lib.Page = undefined;
    try page.start("https://sites2-pipes.test");
    defer page.end();
    var counts: [2]u64 = undefined;
    for ([_][]const u8{ "3", "103" }, &counts) |chunks, *count| {
        const script = try std.fmt.allocPrint(testing.allocator,
            \\globalThis.done = ''; {{ let i = 0, k = 0;
            \\new ReadableStream({{ pull(c) {{ if (i++ < {s}) c.enqueue(i); else c.close(); }} }}).pipeThrough(new TransformStream())
            \\  .pipeTo(new WritableStream({{ write() {{ k++; }} }})).then(() => {{ done = String(k); }}); }} 'ok'
        , .{chunks});
        defer testing.allocator.free(script);
        const before = made();
        try rounds_lib.expectEval(page.realm, script, "ok");
        try turns(&page);
        count.* = made() - before;
        try rounds_lib.expectEval(page.realm, "done", chunks);
    }
    errdefer std.debug.print("{d} promises for 3 chunks, {d} for 103\n", .{ counts[0], counts[1] });
    // The one that pipeTo() gives. Nobody gets pipeThrough()'s.
    try testing.expectEqual(@as(u64, 1), counts[0]);
    try testing.expectEqual(@as(u64, 1), counts[1]);
}

test "a pipe's writes, its close and its end come in their turns" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://sites2-pipes.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = []; globalThis.settle = {};
        \\const later = (name) => new Promise((resolve, reject) => { settle[name] = { resolve, reject }; });
        \\const sink = (name) => new WritableStream({ write(c) { told.push(`${name} writes ${c}`); return c === 'late' ? later(name) : undefined; }, close() { told.push(`${name} closes`); return later(name + ' close'); }, abort(e) { told.push(`${name} aborts ${e}`); } });
        \\const source = (...chunks) => new ReadableStream({ start(c) { for (const x of chunks) c.enqueue(x); c.close(); }, cancel(e) { told.push(`cancel ${e}`); } });
        \\source('a', 'late').pipeTo(sink('one')).then(() => told.push('one has ended'));
        \\source('a', 'late').pipeTo(sink('two')).catch((e) => told.push(`two fails: ${e}`));
        \\source('a').pipeTo(sink('three')).catch((e) => told.push(`three fails: ${e}`));
        \\source('late').pipeTo(sink('four'), { preventClose: true }).then(() => told.push('four has ended'));
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "told.splice(0).sort().join('; ')", "four writes late; one writes a; one writes late; three closes; three writes a; two writes a; two writes late");
    try rounds_lib.expectEval(page.realm, "settle.one.resolve(); settle.two.reject('no'); settle['three close'].reject('not this either'); settle.four.resolve(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "told.splice(0).join('; ')", "one closes; three fails: not this either; four has ended; two fails: no");
    try rounds_lib.expectEval(page.realm, "settle['one close'].resolve(); 'ok'", "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "told.join('; ')", "one has ended");
}
