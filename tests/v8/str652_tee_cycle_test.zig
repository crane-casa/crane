//! A tee nobody can reach goes: its source, its reader and both branches (GitHub #652).
//!
//! `response.clone()` and `tee()` leave a source stream whose reader the tee has, and two branches. What can still move them is the source's own
//! producer; they are linked to each other (Blink's TeeEngine traces the stream, the reader, the branches and the cancel promise,
//! core/streams/tee_engine.cc), so once script has let go of the branches and of the producer all of them go. A tee that holds its source by a
//! handle of its own, until the source closes, is a root instead, and so is the promise of a branch's cancel(), which waits for the other branch.
//!
//! The first test counts them. The second pins the other side: the source's controller alone keeps the branches, and either branch the cancel
//! promise.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

test "a tee nobody can reach goes" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-tee-cycle.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    var held = false;
    for ([_]struct { []const u8, []const u8, usize }{
        .{ "tee()", "new ReadableStream().tee();", 7 },
        .{ "tee() of a byte stream", "new ReadableStream({ type: 'bytes' }).tee();", 7 },
        .{ "a branch read", "const [a] = new ReadableStream().tee(); a.getReader().read().then(() => a);", 8 },
        .{ "a byte branch read", "const [a] = new ReadableStream({ type: 'bytes' }).tee(); a.getReader({ mode: 'byob' }).read(new Uint8Array(1)).then(() => a);", 8 },
        .{ "a branch canceled, its cancel() awaited", "const source = new ReadableStream(); const [a] = source.tee(); a.cancel().then(() => source);", 7 },
        .{ "a byte branch canceled, its cancel() awaited", "const source = new ReadableStream({ type: 'bytes' }); const [a] = source.tee(); a.cancel().then(() => source);", 7 },
        .{ "a tee of a branch", "const [a] = new ReadableStream().tee(); a.tee();", 12 },
        .{ "a chunk read by one branch", "const [a] = new ReadableStream({ start(c) { c.enqueue(1); } }).tee(); a.getReader().read().then(() => a);", 8 },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 500; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        if (!try collect_now.expectCollectedLater(&page, case[0], source, 500 * case[2])) held = true;
    }
    if (held) return error.HeldForGood;
}

test "a source's controller keeps the branches, and either branch the cancel promise" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-tee-kept.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    // Script keeps the producers, what names each case in the log, and for the last two the branch still open.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = {};
        \\for (const type of [undefined, 'bytes']) {
        \\  const name = type ?? 'default'; const chunk = (n) => type ? new Uint8Array([n]) : n;
        \\  const open = (as) => { let c; const branches = new ReadableStream({ type, start(x) { c = x; } }).tee(); kept[name + as] = c; return branches; };
        \\  { const [a, b] = open(' error'); for (const [n, s] of [['a', a], ['b', b]]) s.getReader().closed.catch((e) => log.push(name + ' ' + n + ' ' + e)); }
        \\  { const [a, b] = open(' chunk'); (async () => { for await (const x of a) log.push(name + ' a ' + x); log.push(name + ' a ends'); })(); (async () => { for await (const x of b) log.push(name + ' b ' + x); log.push(name + ' b ends'); })(); }
        \\  { const [a, b] = open(' close'); b.getReader().read(); a.cancel(1).then((v) => log.push(name + ' closed: ' + v)); }
        \\  { const [a, b] = open(' cancel'); a.cancel(1).then((v) => log.push(name + ' canceled: ' + v)); kept[name + ' b'] = b; }
        \\  kept[name + ' put'] = (n) => kept[name + ' chunk'].enqueue(chunk(n));
        \\}
        \\'ok'
    , "ok");
    try turns(&page);
    for ([_]struct { []const u8, []const u8 }{
        .{ "kept['default put'](1); kept['bytes put'](1);", "bytes a 1,bytes b 1,default a 1,default b 1" },
        .{ "kept['default put'](2); kept['default chunk'].close(); kept['bytes put'](2); kept['bytes chunk'].close();", "bytes a 2,bytes a ends,bytes b 2,bytes b ends,default a 2,default a ends,default b 2,default b ends" },
        .{ "kept['default error'].error('no'); kept['bytes error'].error('no');", "bytes a no,bytes b no,default a no,default b no" },
        .{ "kept['default close'].close(); kept['bytes close'].close();", "bytes closed: undefined,default closed: undefined" },
        .{ "kept['default b'].cancel(2); kept['bytes b'].cancel(2);", "bytes canceled: undefined,default canceled: undefined" },
    }) |step| {
        const source = try std.fmt.allocPrint(testing.allocator, "collectNow(); {s} collectNow(); 'ok'", .{step[0]});
        defer testing.allocator.free(source);
        try rounds_lib.expectEval(page.realm, source, "ok");
        try turns(&page);
        rounds_lib.expectEval(page.realm, "log.splice(0).sort().join()", step[1]) catch |err| {
            std.debug.print("after {s}\n", .{step[0]});
            return err;
        };
    }
}

fn turns(page: *rounds_lib.Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}
