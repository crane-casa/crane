//! ins653 (GitHub #758): what a collection finds dead goes in steps while script goes on, as the page makes its next nodes
//! (dom.refcount_teardown.releaseDead, runtime.lifetime.Step), and all of it at the next turn of the event loop.
//!
//! All of it went at the first return to script, or was weighed and queued: tens of megabytes read from main memory to be
//! freed, and written again when the cache had forgotten them. What this file pins:
//! - it engages: after a collection in the middle of a script a part is freed and the rest waits; making more frees more; and a
//!   page that goes on makes its nodes where the dead were;
//! - the figure the engine is told has none of what waits, and every book is right when the last of it has gone;
//! - what waits holds nothing it did not hold: a node that lives on is itself, whatever became of its wrapper;
//! - the end of the task, a collection that is asked for, the next collection and the end of a frame each take what waits;
//! - of many trees a full collection weighs a part, and comes within a few hundredths of what they hold.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");
const prepared_elements = dom.prepared_elements;
/// What a step frees at the least, in nodes: half a megabyte of them.
const nodes_of_a_step = 1024;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return engine.deferredTeardownOf(page.browser.getAgent().?).?;
}

/// The event loop turns until the queue is empty.
fn turn(page: h.Page) !void {
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (queueOf(page).isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

fn settle(page: h.Page) !void {
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try turn(page);
}

/// `tree` has 301 nodes, and a copy of it is the smallest part of a step.
const page_start =
    \\globalThis.place = document.body.appendChild(document.createElement('section'));
    \\globalThis.tree = document.createElement('ul'); tree.innerHTML = '<li class="row"><a href="#x">text</a><b>bold</b></li>'.repeat(50);
    \\globalThis.copies = (n, of = tree) => { for (let i = 0; i < n; i++) of.cloneNode(true).nodeType; };
    \\// A young collection or two, in the middle of the script, and the return to it that follows.
    \\globalThis.young = () => { for (let i = 0; i < 300000; i++) globalThis.garbage = [i]; place.title = 'x'; };
;

const nodes_of_a_copy = 301;

const Books = struct {
    nodes: usize,
    held: usize,
    freed: u64,

    fn of(page: h.Page) !Books {
        const scope = try scopeOf(page);
        return .{ .nodes = dom.instance_bridge.entryCount(scope), .held = scope.dom_memory.held(), .freed = queueOf(page).books.freed_nodes };
    }
};

fn waitsForTheNext() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run("copies(3)");
    try settle(page);
    const memory = &(try scopeOf(page)).dom_memory;
    const start = try Books.of(page);
    // Of 300 copies a step frees a few dozen at the most.
    try page.run("copies(300); young();");
    const first = try Books.of(page);
    errdefer std.debug.print("{d} freed at the first step, {d} nodes wait, {d} bytes foretold of {d}, {d} alive\n", .{ first.freed - start.freed, first.nodes - start.nodes, memory.predicted, memory.held() - start.held, memory.live });
    try testing.expect(first.freed - start.freed >= nodes_of_a_step);
    try testing.expect(first.freed - start.freed < 150 * nodes_of_a_copy);
    try testing.expect(first.nodes - start.nodes >= 150 * nodes_of_a_copy);
    // What waits is about what was foretold, and none of what lives.
    try testing.expect(memory.predicted >= (first.held - start.held) / 10 * 9 and memory.live <= start.held + 1024 * 1024);
    // More goes as more is made: a quarter more than that, where there is no more to be found dead.
    try page.run("copies(40);");
    const next = try Books.of(page);
    errdefer std.debug.print("then {d} freed of {d} made\n", .{ next.freed - first.freed, 40 * nodes_of_a_copy });
    try testing.expect(next.freed - first.freed >= 40 * nodes_of_a_copy and next.freed - first.freed < 160 * nodes_of_a_copy);
    // They were written where the dead were, but for the first few and the newest of the dead, which wait.
    const asked = (try scopeOf(page)).slab.stats().total_allocated;
    try page.run("copies(20);");
    try testing.expect((try scopeOf(page)).slab.stats().total_allocated - asked < 10 * nodes_of_a_copy);
    // The end of the task has all of it.
    try turn(page);
    try testing.expectEqual(@as(usize, 0), memory.predicted);
    try settle(page);
    const end = try Books.of(page);
    try testing.expectEqual(start.nodes, end.nodes);
    try testing.expectEqual(start.held, end.held);
    try testing.expectEqual(memory.live, memory.held());
    try dom.refcount.verifyTree(try page.node("document"));
}

test "what a collection finds dead waits for the page's next nodes, and for no longer than the task" {
    try h.onFreshThread(waitsForTheNext);
}

/// Each takes what waits, whole.
const enders = [_]struct { what: []const u8, source: []const u8 }{
    .{ .what = "a collection that script asks for", .source = "TestUtils.gc();" },
    .{ .what = "one asked for inside a conversion", .source = "document.createElement({ toString() { TestUtils.gc(); return 'p'; } });" },
};

fn whatEndsTheWait() !void {
    for (enders) |ender| {
        errdefer std.debug.print("{s}\n", .{ender.what});
        const page = try h.Page.open();
        defer page.close();
        try page.run(page_start);
        try page.run("copies(3)");
        try settle(page);
        const start = try Books.of(page);
        try page.run("copies(200); young();");
        try testing.expect((try Books.of(page)).nodes - start.nodes >= 50 * nodes_of_a_copy);
        try page.run(ender.source);
        // What the queue has left is its own.
        const memory = &(try scopeOf(page)).dom_memory;
        try testing.expectEqual(@as(usize, 0), memory.predicted);
        try turn(page);
        const end = try Books.of(page);
        // The one it made itself lives or not.
        try testing.expect(end.nodes - start.nodes <= 1);
    }
}

test "a collection that is asked for takes what waits for a step" {
    try h.onFreshThread(whatEndsTheWait);
}

fn theNextCollection() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run("copies(3)");
    try settle(page);
    const start = try Books.of(page);
    // Small copies, which leave most of the first round's dead waiting when the second collection comes.
    try page.run("copies(300); young(); copies(4); young();");
    const second = try Books.of(page);
    errdefer std.debug.print("{d} nodes wait after the second collection\n", .{second.nodes - start.nodes});
    try testing.expect(second.nodes - start.nodes <= 10 * nodes_of_a_copy);
    // And a page that goes on and on never has more than two rounds.
    var most: usize = 0;
    for (0..6) |_| {
        try page.run("copies(150); young();");
        most = @max(most, (try Books.of(page)).nodes - start.nodes);
    }
    errdefer std.debug.print("{d} nodes at the most\n", .{most});
    try testing.expect(most <= 310 * nodes_of_a_copy);
    try settle(page);
    const end = try Books.of(page);
    try testing.expectEqual(start.nodes, end.nodes);
    try testing.expectEqual(start.held, end.held);
}

test "no more than one collection's dead wait: the next one's first step takes what is left" {
    try h.onFreshThread(theNextCollection);
}

fn whatLivesOn() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    // Each tree has a wrapper that dies while the tree lives: held from its inside, in the page, or by a node of it that script
    // finds again by another way. Before the step that lets the wrapper's reference go, and after.
    try page.run(
        \\globalThis.held = []; globalThis.wrong = [];
        \\globalThis.look = (when) => {
        \\  for (let i = 0; i < held.length; i++) {
        \\    const li = held[i], ul = li.parentNode;
        \\    if (ul.localName !== 'ul' || ul.childNodes.length !== 50 || ul.children[i % 50] !== li || li.firstChild.textContent !== 'text') wrong.push(when + ' ' + i);
        \\    if (i % 3 === 0 && ul.parentNode !== place) wrong.push(when + ' ' + i + ' is not in its place');
        \\  }
        \\};
        \\for (let i = 0; i < 120; i++) { const copy = tree.cloneNode(true); held.push(copy.children[i % 50]); if (i % 3 === 0) place.append(copy); copies(1); }
        \\young(); look('at once');
        \\copies(20); look('later');
        \\// Trees whose references wait change hands: some go into the page, some out of it, and some lose what script held.
        \\for (let i = 0; i < 120; i++) { const ul = held[i].parentNode; if (i % 3 === 0) ul.remove(); else if (i % 3 === 1) place.append(ul); }
        \\for (let i = 0; i < 120; i++) if (i % 3 === 0) place.append(held[i].parentNode);
        \\young(); copies(20); look('moved');
        \\held.length = 60; place.textContent = ''; for (let i = 0; i < 60; i++) if (i % 3 === 0) place.append(held[i].parentNode);
        \\young(); copies(40); look('let go');
        \\if (wrong.length) throw new Error(wrong.length + ': ' + wrong.slice(0, 5).join('; '));
    );
    try dom.refcount.verifyTree(try page.node("document"));
    try turn(page);
    try page.run("look('at the end'); if (wrong.length) throw new Error(wrong.slice(0, 5).join('; '));");
    try dom.refcount.verifyTree(try page.node("document"));
    try page.run("held.length = 0; place.textContent = '';");
    try settle(page);
    const start = try Books.of(page);
    try settle(page);
    try testing.expectEqual(start.nodes, (try Books.of(page)).nodes);
}

test "a tree that lives on is itself while the reference of a dead wrapper of it waits" {
    try h.onFreshThread(whatLivesOn);
}

fn aFrameEnds() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run("copies(3); document.body.append(document.createElement('iframe')); frames[0].document.body.append(1); document.querySelector('iframe').remove();");
    try settle(page);
    const start = try Books.of(page);
    for (0..3) |_| {
        // The dead of two documents wait, and one of them goes with its realm.
        try page.run(
            \\(() => {
            \\  const frame = document.body.appendChild(document.createElement('iframe')), theirs = frames[0].document, there = theirs.importNode(tree, true);
            \\  for (let i = 0; i < 80; i++) { copies(1); copies(1, there); theirs.createElement('p').attachShadow({ mode: 'open' }).append('text'); }
            \\  young(); frame.remove(); copies(10);
            \\})();
        );
        try turn(page);
    }
    try settle(page);
    const end = try Books.of(page);
    try testing.expectEqual(start.nodes, end.nodes);
    try testing.expectEqual(start.held, end.held);
}

test "a frame that ends while its dead wait takes them with it" {
    try h.onFreshThread(aFrameEnds);
}

fn aPartIsWeighed() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    // Trees of three kinds by turns, and lone nodes between them.
    try page.run("globalThis.small = document.createElement('p'); small.innerHTML = '<b>x</b>y'; globalThis.other = document.createElement('div'); other.append(tree.cloneNode(true), tree.cloneNode(true));");
    try page.run("globalThis.kinds = (n) => { const all = []; for (let i = 0; i < n; i++) all.push([tree, other, small][i % 3].cloneNode(true), document.createElement('i')); }; kinds(6);");
    try settle(page);
    const start = try Books.of(page);
    const books = &queueOf(page).books;
    const before = books.*;
    try page.run("kinds(420);");
    const dropped = (try Books.of(page)).held - start.held;
    try page.run("TestUtils.gc();");
    const foretold = books.predicted_bytes - before.predicted_bytes;
    errdefer std.debug.print("{d} bytes foretold of {d}\n", .{ foretold, dropped });
    try testing.expect(foretold >= dropped / 100 * 95 and foretold <= dropped / 100 * 105);
    try testing.expectEqual(before.mispredicted, books.mispredicted);
    try settle(page);
    const end = try Books.of(page);
    try testing.expectEqual(start.nodes, end.nodes);
    try testing.expectEqual(start.held, end.held);
}

test "of many dead trees a full collection weighs a part, and knows within a twentieth what all of them hold" {
    try h.onFreshThread(aPartIsWeighed);
}
