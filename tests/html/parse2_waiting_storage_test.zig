//! The storage that dead nodes leave to their document's next ones waits for these, not for the page to rest (GitHub #680).
//!
//! A document keeps the memory of the elements, texts and comments that a collection found dead, as many as it made, for its
//! next ones (runtime.DeadStorage). What the next ones did not take went at a safe point that frees many others, or when the
//! event loop had nothing to do for a second. A page that stops making them has no such safe point, and one that goes on with
//! something else has no such second: after a round of 300,000 elements 9.5 MB waited for as long as the page animated,
//! measured or computed. What this file pins:
//! - it goes at the first collection that nobody took any before, or left any before, since the collection before that;
//! - not while the page makes nodes, though nothing dies: a list that is built and kept has collections in the middle of it;
//! - what died and what was made since count from the last safe point as before: a page that comes back to it finds the storage
//!   again after its next round.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const prepared_elements = h.dom.prepared_elements;

const round_size = 5000;
const round = "(function () { for (let i = 0; i < 5000; i++) document.createElement('div'); })();";

fn openPage() !h.Page {
    const page = try h.Page.open();
    errdefer page.close();
    // The first of a name is made by the steps; the next prepares.
    try page.run("document.createElement('div'); document.createElement('div'); globalThis.kept = [];");
    return page;
}

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

fn goes() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const alive = scope.slab.stats().currently_allocated;
    for (0..2) |_| {
        try page.run(round);
        try page.run("TestUtils.gc();");
        try testing.expect(prepared_elements.resting(scope) >= round_size - 100);
        // The page does something else, and no node is made or dropped. The last of the round, which a register still named, may
        // die here.
        try page.run("globalThis.last = [1, 2, 3].map(String); TestUtils.gc();");
        try page.run("TestUtils.gc();");
        try page.run("TestUtils.gc();");
        try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
        try testing.expect(scope.slab.stats().currently_allocated <= alive + 10);
    }
}

test "the storage of a page's dead nodes goes at a collection when nothing took any or left any since the one before (GitHub #680)" {
    try h.onFreshThread(goes);
}

fn staysWhileTaken() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run(round);
    try page.run("TestUtils.gc();");
    const waited = prepared_elements.resting(scope);
    try testing.expect(waited >= round_size - 100);
    // A list that the page keeps: nothing dies, and there is a collection after each fifth of it.
    const before = scope.slab.stats().total_allocated;
    for (0..5) |_| try page.run("(function () { for (let i = 0; i < 800; i++) kept.push(document.createElement('div')); })(); TestUtils.gc();");
    const asked = scope.slab.stats().total_allocated - before;
    errdefer std.debug.print("{d} waited, {d} of 4,000 were asked of the heap, {d} wait\n", .{ waited, asked, prepared_elements.resting(scope) });
    // All but the newest thousand were there to be written into (DeadStorage.leastAge).
    try testing.expect(asked <= 300);
    try testing.expect(prepared_elements.resting(scope) <= waited - 3700);
}

test "the storage of a page's dead nodes stays while the page builds a list that it keeps, whatever collections come (GitHub #680)" {
    try h.onFreshThread(staysWhileTaken);
}
