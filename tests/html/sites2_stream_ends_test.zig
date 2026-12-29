//! A stream that has ended, its controller, its reader and its writer hold nothing: they end with nothing run for them, as other small objects do
//! (runtime.VTable.ends_plainly; node650_plain_ends_test.zig). `body.pipeThrough(new TextDecoderStream())`, read to its end, is thirteen objects, of which six
//! have a wrapper: what script has not seen - seven of them - is a part of what it has, and ends with that (GitHub #2051). All six but the Response end so.
//!
//! A Debug build runs the destruction chain beside every plain end, and stops at one that gives anything back.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// `each`, statements of an async function that add to `done` when they saw what they should, run 100 times.
fn run(fixture: *Fixture, comptime each: []const u8) !i64 {
    const source = "globalThis.done = 0; globalThis.failed = ''; (async () => { for (let i = 0; i < 100; i++) { " ++ each ++ " } })().catch((e) => { failed = String(e); }); 'ok'";
    // The first of the realm leaves what the realm keeps of the interfaces.
    var ended: i64 = 0;
    // counted wait: two rounds, of which the second one counts.
    for (0..2) |_| {
        try fixture.collect();
        const before = try fixture.counter("plain_object_ends");
        try fixture.expectOk(source);
        const waiting: give_up.Deadline = .default();
        while (true) {
            const said = try engine.evaluateClassicScriptToString(try fixture.realm(), .{ .utf8 = "failed || String(done)" }, "", null, testing.allocator, .{ .report = bind621_page.ignoreReport });
            defer testing.allocator.free(said);
            if (std.mem.eql(u8, said, "100")) break;
            _ = std.fmt.parseInt(u32, said, 10) catch {
                std.debug.print("the script failed: {s}\n", .{said});
                return error.ScriptFailed;
            };
            try waiting.check("a hundred streams to be read");
            _ = try fixture.browser.runEventLoopBlocking(5);
        }
        try fixture.collect();
        ended = try fixture.counter("plain_object_ends") - before;
    }
    return ended;
}

/// What it is, the statements, and how many objects with a wrapper it makes, which hold nothing when they are done. (A Response with a body does: that goes
/// with it.)
const Case = struct { []const u8, []const u8, i64 };

test "streams that have ended hold nothing" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const read = "let t = ''; for (let c; !(c = await r.read()).done;) t += c.value; if (t === 'x') done++;";
    var wrong: usize = 0;
    inline for ([_]Case{
        .{ "a body through a decoder", "const r = new Response('x').body.pipeThrough(new TextDecoderStream()).getReader(); " ++ read, 5 },
        .{ "a body", "const r = new Response('x').body.getReader(); let n = 0; for (let c; !(c = await r.read()).done;) n += c.value.length; if (n === 1) done++;", 2 },
        .{ "script's own stream", "const r = new ReadableStream({ start(c) { c.enqueue('x'); c.close(); } }).getReader(); " ++ read, 3 },
        .{ "script's own sink", "const s = new WritableStream({ write(c) { if (c === 'x') done++; } }), w = s.getWriter(); w.write('x'); await w.close();", 3 },
        .{ "script's own transform", "const t = new TransformStream(), w = t.writable.getWriter(), r = t.readable.getReader(); w.write('x'); w.close(); let s = ''; for (let c; !(c = await r.read()).done;) s += c.value; if (s === 'x') done++;", 5 },
    }) |case| {
        const ended = try run(&fixture, case[1]);
        // Of a hundred of each: a word of an old frame may still name one or two.
        if (ended < case[2] * 95 or ended > case[2] * 100 + 20) {
            std.debug.print("{s}: {d} objects ended plainly, not {d}\n", .{ case[0], ended, case[2] * 100 });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}
