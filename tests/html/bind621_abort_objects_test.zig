//! Lane bind621 (GitHub #950, #927): the signals and the Headers objects that a page drops hold nothing, as most of its events do (GitHub #650).
//!
//! A page makes a controller for each request that it may cancel, and reads a response's `headers` once. Each object had a block of its own
//! beside its State, and at its end a chain of steps that found nothing to do; the two blocks went back to the heap, which was asked for two
//! like them for the next one.
//!
//! - a signal that nobody followed or timed, and a Headers object whose list is its Response's, or was never written, end together with the
//!   others of their collection;
//! - one that had anything goes by its steps, though it has nothing any more: what it asked of the heap is still its own;
//! - the next ones are written in the storage of the dead, and are new whatever those were.
const std = @import("std");
const testing = std.testing;
const h = @import("refcount_holders_helpers.zig");
const runtime = h.runtime;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

fn drop(comptime made: []const u8) []const u8 {
    return "(() => { for (let i = 0; i < 300; i++) { " ++ made ++ "; } })(); 'ok'";
}

/// The page's objects of the interface `name`, by the Browser's slab.
fn live(fixture: *Fixture, name: []const u8) usize {
    var count: usize = 0;
    var slots = fixture.browser.scope.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

test "the signals and the Headers objects that a page dropped end together, but for those that had anything" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // How many objects of each turn end together: the controllers, that hold no more than their signals' names, always do.
    const Row = struct { made: []const u8, interface: []const u8, ends: comptime_int };
    const rows = comptime [_]Row{
        .{ .made = drop("new AbortController().signal"), .interface = "AbortSignal", .ends = 2 },
        .{ .made = drop("const c = new AbortController(); if (c.signal.aborted) throw 0; c.abort({ i })"), .interface = "AbortSignal", .ends = 2 },
        // A signal that another follows names it in its place, and so does the one that follows; one that has more of them than have a place
        // there gives the block back as it ends (evt657_r54_any_of_two_test.zig). One that was given to a listener goes by its steps; one
        // that somebody listens to, or listened to, lets go of that as it ends (evt657_r48_heard_targets_test.zig).
        .{ .made = drop("AbortSignal.any([new AbortController().signal])"), .interface = "AbortSignal", .ends = 3 },
        .{ .made = drop("AbortSignal.any([new AbortController().signal, new AbortController().signal])"), .interface = "AbortSignal", .ends = 5 },
        .{ .made = drop("new AbortController().signal.onabort = () => {}"), .interface = "AbortSignal", .ends = 2 },
        .{ .made = drop("const s = new AbortController().signal, f = () => {}; s.addEventListener('abort', f); s.removeEventListener('abort', f)"), .interface = "AbortSignal", .ends = 2 },
        .{ .made = drop("const s = new AbortController().signal, f = () => {}; document.body.addEventListener('x', f, { signal: s }); document.body.removeEventListener('x', f)"), .interface = "AbortSignal", .ends = 1 },
        .{ .made = drop("new Headers()"), .interface = "Headers", .ends = 1 },
        .{ .made = drop("new Response().headers"), .interface = "Headers", .ends = 2 },
        // A Response that was given anything goes by its steps, and its Headers object does not.
        .{ .made = drop("new Response('x', { headers: { a: 'b' } }).headers"), .interface = "Headers", .ends = 1 },
        .{ .made = drop("new Headers({ a: 'b' })"), .interface = "Headers", .ends = 0 },
        .{ .made = drop("const h = new Headers(); h.append('a', 'b'); h.delete('a')"), .interface = "Headers", .ends = 0 },
        .{ .made = drop("for (const pair of new Response('x', { headers: { a: 'b' } }).headers) if (pair[0] === 'b') throw 0"), .interface = "Headers", .ends = 0 },
    };
    inline for (rows) |row| {
        const before = live(&fixture, row.interface);
        // What the page keeps for them once is made.
        try fixture.expectOk(row.made);
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        const ends = try fixture.counter("plain_object_ends");
        try fixture.expectOk(row.made);
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        const ended = try fixture.counter("plain_object_ends") - ends;
        errdefer std.debug.print("{d} ended together, and {d} are left of {d}, of {s}\n", .{ ended, live(&fixture, row.interface), before, row.made });
        // (What the loop's last turns made may still be named by the call's frame; the test's own steps end an event or two.)
        try testing.expect(ended >= 300 * row.ends - 16 and ended <= 300 * row.ends + 60);
        // Each is gone, however it went.
        try testing.expect(live(&fixture, row.interface) <= before + 8);
    }
}

const round_size = 5000;

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 5000; i++) { " ++ made ++ "; } })();";
}

fn deadOnesAreTheNextOnes() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    // What a round makes, and how many objects each turn of it does.
    const kinds = comptime [_]struct { []const u8, usize }{
        .{ round("const c = new AbortController(), s = c.signal; if (s.aborted || s.reason !== undefined || s !== c.signal) throw new Error('aborted'); if (i % 3 === 0) c.abort(i)"), 2 },
        .{ round("const h = new Headers(); if (h.has('a') || h.get('b') !== null) throw new Error([...h]); if (i % 3 === 0) h.append('a', i)"), 1 },
        .{ round("const r = new Response(), h = r.headers; if (r.status !== 200 || r.statusText || r.type !== 'default' || r.body || h.has('a') || h !== r.headers) throw new Error(r.status); if (i % 3 === 0) h.append('a', i)"), 2 },
    };
    inline for (kinds) |entry| {
        const kind = entry[0];
        // The first round's nobody counted; what the second's leave stays.
        for (0..2) |_| {
            try page.run(kind);
            try page.run("TestUtils.gc();");
        }
        for (0..3) |_| {
            const before = scope.slab.stats().total_allocated;
            try page.run(kind);
            const asked = scope.slab.stats().total_allocated - before;
            errdefer std.debug.print("{d} objects asked of the heap, of {s}\n", .{ asked, kind });
            // The newest dead may not be issued yet, and a third of the lists end by their steps.
            try testing.expect(asked < round_size * entry[1] * 2 / 3);
            try page.run("TestUtils.gc();");
        }
    }
}

test "a new signal and a new Headers object are written in a dead one's storage, and are new whatever that was" {
    try h.onFreshThread(deadOnesAreTheNextOnes);
}
