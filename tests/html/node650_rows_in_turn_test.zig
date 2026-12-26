//! The dead objects of a page that drops several kinds in turn end in rows, as those of one kind do (GitHub #928).
//!
//! The objects that a collection found dead end in rows of one interface, each in a loop of that interface's own (#973). A page
//! drops a controller with the reason that it was aborted with, a request with its headers and its signal: there each object was a
//! row of its own, and ended by itself, 340 instructions for the 100 of one in a row. The run is put in order before it ends.
//!
//! What this file pins:
//! - of such objects nearly all end in rows, two kinds, three or five in turn, and next to none is looked at in vain;
//! - what each of them held is let go of once, whatever the others beside it were: one with something to end, one that lives on in a
//!   frame, one that is no wrapper's end at all.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");
const builtin = @import("builtin");

/// How many objects of each kind a round makes: more than twice as many as a realm lets rest before it takes one again.
const turns = 3_000;
const rounds = 3;

const Made = struct {
    what: []const u8,
    make: []const u8,
    objects: usize,
};

const made = [_]Made{
    .{ .what = "a controller and its reason", .make = "new AbortController().abort();", .objects = 2 },
    .{ .what = "a controller and its signal", .make = "new AbortController().signal;", .objects = 2 },
    .{ .what = "a controller, its signal and its reason", .make = "const c = new AbortController(); c.signal; c.abort();", .objects = 3 },
    .{ .what = "two of a kind and one of another", .make = "new EventTarget(); new EventTarget(); new Event('ping');", .objects = 3 },
    .{ .what = "five kinds in turn", .make = "new Event('ping'); new EventTarget(); new AbortController(); new URL('https://a.test/'); new Headers();", .objects = 5 },
};

fn counterOf(name: []const u8) !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, name)) return @intCast(counter.value);
    return error.CounterMissing;
}

fn makeAndDrop(page: h.Page, source: []const u8) !void {
    try page.run(source);
    while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
}

fn endInRows() !void {
    const page = try h.Page.open();
    defer page.close();
    var failed = false;
    for (made) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); TestUtils.gc();", .{ turns, case.make });
        defer testing.allocator.free(source);
        // The first two make the storage that rows leave their objects in, and the count of what the page makes.
        for (0..2) |_| try makeAndDrop(page, source);
        const looks_before = try counterOf("row_looks");
        const ends_before = try counterOf("row_ends");
        for (0..rounds) |_| try makeAndDrop(page, source);
        const objects = rounds * turns * case.objects;
        const looks = (try counterOf("row_looks") - looks_before) * 100 / objects;
        const ends = (try counterOf("row_ends") - ends_before) * 100 / objects;
        // (Of each run the first of each kind ends by itself, which finds out what a row of them needs.)
        if (ends < 80 or looks > ends + 5) {
            std.debug.print("{s}: of a hundred objects {d} ended in a row, and {d} records were looked at\n", .{ case.what, ends, looks });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "node650: the dead objects of a page that drops several kinds in turn end in rows" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(endInRows);
}

fn eachOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    // Beside those that hold nothing: a signal somebody listens to, a response with a body that nobody read, an exception with a long
    // message, a list with a finalizer that is no wrapper's (an observable array's), and the objects of a frame's realm.
    try page.run(
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.kept = [];
        \\globalThis.turn = function (i) {
        \\  const c = new AbortController();
        \\  if (i % 3 === 0) c.signal.addEventListener('abort', () => { heard += 1; });
        \\  if (i % 5 !== 0) c.abort(i % 2 ? undefined : new DOMException('a message that is longer than the thirty-six bytes of its room ' + i, 'AbortError'));
        \\  new Response(i % 4 === 0 ? 'text ' + i : null, { headers: { 'x-a': 'b' + i } });
        \\  new frame.contentWindow.Event('x');
        \\  if (i % 11 === 0) new frame.contentWindow.AbortController().abort();
        \\  if (i % 7 === 0) { const root = document.createElement('div').attachShadow({ mode: 'open' }); root.adoptedStyleSheets = [new CSSStyleSheet()]; }
        \\  new Event('y'); new URL('https://a.test/' + i);
        \\  if (i % 97 === 0) kept.push(c, new Headers([['n', String(i)]]));
        \\};
        \\globalThis.heard = 0;
    );
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try makeAndDrop(page, "(function () { for (let i = 0; i < 3000; i++) turn(i); })();");
        try makeAndDrop(page, if (round % 2 == 0) "TestUtils.gc();" else "globalThis.last = []; (function () { for (let i = 0; i < 1000000; i++) last = [last.length, i]; })(); document.createElement('i');");
        try page.run(
            \\for (let i = 0; i < kept.length; i += 2) {
            \\  const c = kept[i], n = Number(kept[i + 1].get('n')) % 3000;
            \\  if (!(c instanceof AbortController) || c.signal !== c.signal || c.signal.aborted !== (n % 5 !== 0)) throw new Error('a kept controller is another');
            \\}
            \\if (heard !== 3000 / 3 - 3000 / 15) throw new Error('heard ' + heard);
            \\heard = 0;
        );
        // What the frame's realm has goes with it, some of it waiting for its end.
        if (round == 3) try page.run("(function () { for (let i = 0; i < 500; i++) turn(i); })(); heard = 0; frame.remove(); globalThis.frame = document.body.appendChild(document.createElement('iframe'));");
        if (round == 3) try page.run("(function () { for (let i = 0; i < 500; i++) turn(i); })(); heard = 0;");
    }
}

test "node650: what the dead objects of a run held is let go of once, whatever else is in it" {
    try h.onFreshThread(eachOnce);
}
