//! Lane evt657 round 46 (GitHub #947): the dead elements that a page listened to end as a run, as those do that it did nothing with.
//!
//! A page that makes an element, listens to it and drops it does so thousands of times between two collections. Elements that had
//! nothing beside their storage are asked for ten words each, and entered in the books once for all of them (node650, GitHub #650;
//! dom.plain_teardown `freeAlike`). One with a listener was asked, found, freed and entered by itself: 200 instructions more, for a
//! word that names what is to be released with it.
//!
//! The first test counts them, of every kind of thing that the word can name. The second has runs with other elements in them, and
//! asks that nothing stays and nothing goes too soon.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");

fn booksOf(page: h.Page) runtime.gc.DeferredTeardown.Books {
    return page.browser.agent_host.deferred_teardown.books;
}

fn liveNodes(page: h.Page) usize {
    return dom.instance_bridge.entryCount(page.browser.scope);
}

/// Every collection's dead wrappers let go of, and what that left freed.
fn settle(page: h.Page) !void {
    try page.collect();
    const waiting: give_up.Deadline = .default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (page.browser.agent_host.deferred_teardown.isEmpty()) return;
        if (!waiting.on("the queue of dead trees to be empty")) return error.QueueNotEmpty;
    }
}

const Case = struct { what: []const u8, does: []const u8 };

const cases = [_]Case{
    .{ .what = "with a listener", .does = "document.createElement('div').addEventListener('x', heard);" },
    .{ .what = "with a listener of its own", .does = "document.createElement('p').addEventListener('click', () => i);" },
    .{ .what = "with a handler", .does = "document.createElement('span').onclick = heard;" },
    .{ .what = "with three listeners", .does = "const e = document.createElement('div'); e.addEventListener('x', heard); e.addEventListener('y', heard, true); e.addEventListener('a long name of a page', heard);" },
    .{ .what = "of another State", .does = "document.createElement('td').addEventListener('x', heard);" },
    .{ .what = "that is sent an event", .does = "const e = document.createElement('div'); e.addEventListener('x', heard); e.dispatchEvent(new Event('x'));" },
    .{ .what = "with a class list that went before it", .does = "document.createElement('div').classList;" },
};

const round_size = 3000;

fn countedAsOne() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.heard = () => {};");
    var failed = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "(() => {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ round_size, case.does });
        defer testing.allocator.free(source);
        try page.run(source);
        try settle(page);
        const live = liveNodes(page);
        const memory = page.browser.scope.dom_memory.held();
        const before = booksOf(page);
        try page.run(source);
        try settle(page);
        const after = booksOf(page);
        try testing.expectEqual(live, liveNodes(page));
        try testing.expectEqual(memory, page.browser.scope.dom_memory.held());
        const alone = after.freed_lone - before.freed_lone;
        const alike = after.freed_alike - before.freed_alike;
        if (alone < round_size * 9 / 10 or alike < round_size * 8 / 10) {
            std.debug.print("elements {s}: of {d}, {d} were freed at the safe point and {d} of those in a run\n", .{ case.what, round_size, alone, alike });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r46: elements that a page listened to and dropped are freed as one run" {
    try h.onFreshThread(countedAsOne);
}

/// A page's own loop: elements with a listener, or with none, and one in each few that has more, that is something else, or that stays.
const rounds =
    \\globalThis.kept = []; globalThis.log = 0; globalThis.seed = 5;
    \\globalThis.next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; };
    \\globalThis.observer = new MutationObserver(() => {});
    \\globalThis.odd = [
    \\  (e) => { e.id = 'x'; }, (e) => { e.append('text'); }, (e) => { kept.push(e); }, (e) => { e.style.color = 'red'; }, (e) => { e.classList.add('a'); },
    \\  (e) => { e.attachShadow({ mode: 'open' }); }, (e) => { document.createElement('section').append(e); }, (e) => { observer.observe(e, { attributes: true }); },
    \\  (e) => { e.removeEventListener('x', hear); }, (e) => { e.addEventListener('y', () => {}, { signal: controller.signal }); }, (e) => { e.classList; }, (e) => { e.dispatchEvent(new Event('x')); },
    \\  () => { document.createElement('article').addEventListener('x', hear); }, () => { document.createTextNode('t').addEventListener('x', hear); }, () => { new EventTarget().addEventListener('x', hear); },
    \\];
    \\globalThis.hear = () => { log++; };
    \\globalThis.controller = new AbortController();
    \\globalThis.round = (count) => {
    \\  for (let i = 0; i < count; i++) {
    \\    const e = document.createElement(next(9) ? 'div' : 'span');
    \\    if (next(4)) e.addEventListener('x', next(3) ? hear : () => { log += e.isConnected ? 0 : 1; });
    \\    if (next(20) === 0) odd[next(odd.length)](e);
    \\  }
    \\};
;

fn withOthersAmongThem() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(rounds);
    try page.run("round(4000); kept.length = 0; observer.disconnect(); controller.abort(); controller = new AbortController();");
    try settle(page);
    const live = liveNodes(page);
    const memory = page.browser.scope.dom_memory.held();
    for (0..4) |_| {
        try page.run("log = 0; round(4000);");
        try settle(page);
        // Those that script keeps hear, once each, whatever went around them.
        try page.run("{ const had = log; let wants = 0; for (const e of kept) { let one = 0; e.addEventListener('z', () => one++); e.dispatchEvent(new Event('z')); e.dispatchEvent(new Event('x')); wants += one; } if (kept.length < 3 || wants !== kept.length || log - had > kept.length) throw new Error([kept.length, wants, log - had].join()); }");
        try page.run("kept.length = 0; observer.disconnect(); controller.abort(); controller = new AbortController();");
        try settle(page);
        errdefer std.debug.print("live {d} -> {d}, memory {d} -> {d}\n", .{ live, liveNodes(page), memory, page.browser.scope.dom_memory.held() });
        try testing.expectEqual(live, liveNodes(page));
        try testing.expectEqual(memory, page.browser.scope.dom_memory.held());
    }
}

test "evt657 r46: a run of listened elements with others among them leaves nothing, and takes nothing that is kept" {
    try h.onFreshThread(withOthersAmongThem);
}
