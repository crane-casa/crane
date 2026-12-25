//! What a page's callbacks drop ends as what its scripts drop does, a run at a time (GitHub #986, #973), whoever calls them: a timer, a
//! frame, a promise, a listener, an observer, a filter. tests/v8/sel667_callback_runs_test.zig has the rule - what goes there, in which
//! order, and what becomes of its storage - with collections it asks for; here are the browser's own callbacks and V8's own collections.
//!
//! And a range that dies while the parser runs its page's script goes with the others (GitHub #973): it holds the document, which has
//! work of its own waiting, a parser or a lifecycle task, and the end of every hold on such a one was looked at by itself.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const give_up = @import("give_up");

fn counter(name: []const u8) !i64 {
    const counters = try h.engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |one| if (std.mem.eql(u8, one.name, name)) return one.value;
    return error.NoSuchCounter;
}

fn everyCaller() !void {
    const page = try h.Page.open();
    defer page.close();
    const objects = &((page.browser.event_loop orelse return error.NoEventLoop).deferred_teardown orelse return error.NoQueue).dead_objects;
    try page.run(
        \\document.body.innerHTML = '<p id=p>one<b>two</b></p>';
        \\globalThis.done = 0;
        \\globalThis.garbage = () => { let last = []; for (let i = 0; i < 700000; i++) last = [last.length, i]; globalThis.last = last; };
        \\// A young collection finds a round's objects dead, and another one finds the event after it. What an earlier collection found goes at
        \\// the first safe point after a later one, however long it takes: no clock says how many of a round go.
        \\globalThis.work = () => {
        \\  for (let round = 0; round < 6; round++) {
        \\    for (let i = 0; i < 2500; i++) { new Event('x'); document.createTreeWalker(p); }
        \\    garbage();
        \\    new Event('between');
        \\    garbage();
        \\  }
        \\  done++;
        \\};
        \\work();
    );
    for ([_]struct { []const u8, []const u8 }{
        .{ "a timer", "setTimeout(work);" },
        .{ "a frame", "requestAnimationFrame(work);" },
        .{ "a promise's reaction", "setTimeout(() => Promise.resolve().then(work));" },
        .{ "a listener", "setTimeout(() => { p.addEventListener('it', work, { once: true }); p.dispatchEvent(new Event('it')); });" },
        .{ "an observer", "new MutationObserver((_, me) => { me.disconnect(); work(); }).observe(p, { attributes: true }); p.title = 't';" },
        .{ "a filter", "setTimeout(() => document.createTreeWalker(p, 1, () => { work(); return 1; }).nextNode());" },
    }, 1..) |caller, turn| {
        const ends = try counter("plain_object_ends");
        const runs = try counter("plain_object_runs");
        try page.run(caller[1]);
        while (true) {
            _ = try page.browser.runEventLoopBlocking(20);
            var buffer: [64]u8 = undefined;
            const text = try std.fmt.bufPrint(&buffer, "if (done !== {d}) throw new Error('not yet');", .{turn + 1});
            const context = page.browser.current_context orelse return error.NoPage;
            context.runScript(text) catch continue;
            break;
        }
        const ended = try counter("plain_object_ends") - ends;
        const ran = try counter("plain_object_runs") - runs;
        errdefer std.debug.print("{s}: {d} of 30,000 objects ended with nothing to do, in {d} runs\n", .{ caller[0], ended, ran });
        try testing.expect(ended >= 24_000);
        // Sixty-four at a time at most: nearly all went in such runs, and those were long.
        try testing.expect(ran * 64 >= @divTrunc(ended * 3, 4) and ran * 16 <= ended);
    }
    // The loop has nothing to do: none waits for the next one. (How long it takes to say so is the machine's to know: a turn of 20 ms
    // was over before that on a busy one.)
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    const deadline: give_up.Deadline = .default();
    while (objects.resting() != 0) {
        deadline.check("the idle loop to give the storage back") catch return error.NeverGivenBack;
        _ = loop.runOnceBlocking(5);
    }
}

test "what a timer, a frame, a promise, a listener, an observer or a filter calls drops goes a run at a time" {
    try h.onFreshThread(everyCaller);
}

fn whileParsing() !void {
    const page = try h.Page.open();
    defer page.close();
    const context = page.browser.current_context orelse return error.NoPage;
    const before = try counter("plain_object_ends");
    try context.loadHTML(
        \\<!doctype html><body><p id=p>one</p><script>
        \\for (let i = 0; i < 10000; i++) { const r = document.createRange(); if (i % 4 === 0) r.selectNodeContents(p); if (i % 4 === 1) r.setEnd(p, 1); }
        \\TestUtils.gc();
        \\</script>
    , .{ .base_url = "about:blank" });
    const ended = try counter("plain_object_ends") - before;
    errdefer std.debug.print("{d} of 10,000 ranges ended with nothing to do\n", .{ended});
    try testing.expect(ended >= 9_900);
}

test "a range that a script drops while its page is parsed goes with the others" {
    try h.onFreshThread(whileParsing);
}

/// A document's own pending work is what is left of its holds when nobody else holds it, and then its end is looked at still
/// (dom.refcount_teardown.documentDereffed): ranges are the last to hold a document whose parser waits.
fn lastHold() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    const round =
        \\(() => { for (let i = 0; i < 40; i++) {
        \\  // A parser that waits for more, and a node and a range of the document it makes.
        \\  const d = document.implementation.createHTMLDocument('');
        \\  d.open(); d.write('<body><p>some text</p><div>'.repeat(20));
        \\  globalThis.ranges = globalThis.ranges ?? [];
        \\  const r = d.createRange(); if (i % 2) r.selectNodeContents(d.body); else r.setEnd(d, 1);
        \\  ranges.push(r);
        \\} })();
        \\TestUtils.gc(); TestUtils.gc();
        \\ranges.length = 0;
        \\TestUtils.gc(); TestUtils.gc();
    ;
    try page.run(round);
    _ = try page.browser.runEventLoopBlocking(20);
    try page.collect();
    const first = scope.slab.stats().currently_allocated;
    for (0..6) |_| try page.run(round);
    _ = try page.browser.runEventLoopBlocking(20);
    try page.collect();
    const after = scope.slab.stats().currently_allocated;
    errdefer std.debug.print("{d} objects stand after 40 documents, {d} after 280\n", .{ first, after });
    try testing.expect(after <= first + 200);
}

test "a document that only ranges held, its parser still waiting, goes with the last of them" {
    try h.onFreshThread(lastHold);
}
