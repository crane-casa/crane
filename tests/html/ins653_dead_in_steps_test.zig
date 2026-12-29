//! ins653 (GitHub #758): what a collection finds dead goes in steps while script goes on, as the page makes its next nodes
//! (dom.refcount_teardown.releaseDead, runtime.lifetime.LetGo.waits), and all of it at the next turn of the event loop.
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
const ExternalMemory = runtime.gc.ExternalMemory;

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

/// `tree` has 251 nodes, and a copy of it, 35 KB, is the smallest part of a step. Fewer than eight megabytes of them bring no full
/// collection of V8's own: none begins to mark in the middle of a loop here, which would keep the copies made meanwhile. No node
/// has an attribute: how many lists of those the tree has in the end depends on how many copies of it stood at once
/// (dom.element_data AttributeList.max_holders), and they are in the figure.
const page_start =
    \\globalThis.place = document.body.appendChild(document.createElement('section'));
    \\globalThis.tree = document.createElement('ul'); tree.innerHTML = '<li><a>text</a><b>bold</b></li>'.repeat(50);
    \\globalThis.copies = (n, of = tree) => { for (let i = 0; i < n; i++) of.cloneNode(true).nodeType; };
    \\// Some young collections, in the middle of the script, and the return to it that follows.
    \\globalThis.young = () => { for (let i = 0; i < 300000; i++) globalThis.garbage = [i]; place.title = 'x'; };
;

const nodes_of_a_copy = 251;

/// How many of the page's nodes have a wrapper that no collection has found dead (engine.diagnosticCounters `node_wrappers`, a Debug
/// build's count).
fn wrappedNodes(page: h.Page) !usize {
    const Read = struct {
        value: usize = 0,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |one| if (std.mem.eql(u8, one.name, "node_wrappers")) {
                read.value = @intCast(one.value);
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Read.steps, &read);
    return read.value;
}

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
    try page.run("copies(3); young();");
    try settle(page);
    const memory = &(try scopeOf(page)).dom_memory;
    const start = try Books.of(page);
    const wrapped = try wrappedNodes(page);
    const queued = queueOf(page).queued_total;
    // Of 150 copies a step frees sixty or so, and queues none. More of them would have V8 mark its whole heap: it does after eight megabytes that
    // no collection of it freed, and the first step after such a collection takes all that waits.
    try page.run("copies(150); young();");
    const first = try Books.of(page);
    // A young collection drops no wrapper while V8 marks: some of the copies are old by then, and wait for its next full one.
    const unfound = try wrappedNodes(page) - wrapped;
    const found = first.nodes - start.nodes - unfound * nodes_of_a_copy;
    const foretold = (first.held - start.held) / (first.nodes - start.nodes) * found;
    errdefer std.debug.print("{d} freed at the first step, {d} nodes waited, {d} of them found, {d} bytes foretold, and {d} at the end\n", .{ first.freed - start.freed, first.nodes - start.nodes, found, foretold, memory.predicted });
    try testing.expect(first.freed - start.freed >= ExternalMemory.step_bytes / 512);
    try testing.expect(first.freed - start.freed < 75 * nodes_of_a_copy);
    try testing.expect(found >= 75 * nodes_of_a_copy);
    try testing.expectEqual(queued, queueOf(page).queued_total);
    // What waits is about what was foretold, and none of what lives.
    try testing.expect(memory.predicted >= foretold / 10 * 9 and memory.predicted <= foretold / 10 * 11);
    try testing.expectEqual(first.held, memory.live + memory.predicted);
    // Another step when the page has made half a megabyte (ExternalMemory.step_due), which is seventeen copies: one, not all that waits.
    try page.run("copies(24);");
    const next = try Books.of(page);
    errdefer std.debug.print("then {d} freed of {d} made\n", .{ next.freed - first.freed, 24 * nodes_of_a_copy });
    try testing.expect(next.freed - first.freed >= 50 * nodes_of_a_copy and next.freed - first.freed < found);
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

/// A page that has had each element of its rows, as a library does that clears up after them, drops them: what waits
/// is looked at after a step, and each look reads what nobody had for long (GitHub #1995). A tree that several wait for says
/// nothing by itself, so a bound by the nodes that were weighed is none here.
fn looksAreFew() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(page_start);
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(
            \\for (let i = 0; i < 60; i++) {
            \\  place.innerHTML = '<li><div><b>a</b><i>b</i></div><p>c</p></li>'.repeat(100);
            \\  for (const e of place.getElementsByTagName('*')) e.nodeType;
            \\}
            \\young(); copies(24); copies(24);
        );
    }
    errdefer std.debug.print("{d} times {d} wrappers were looked at\n", .{ counts.waiting_weighed, counts.waiting_looks });
    try testing.expect(counts.waiting_weighed != 0);
    try testing.expect(counts.waiting_looks <= 64 * counts.waiting_weighed);
}

test "a look at the dead that wait for a step reads few of them" {
    try h.onFreshThread(looksAreFew);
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
        try page.run("copies(3); young();");
        try settle(page);
        const start = try Books.of(page);
        try page.run("copies(150); young();");
        try testing.expect((try Books.of(page)).nodes - start.nodes >= 75 * nodes_of_a_copy);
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
    try page.run("copies(3); young();");
    try settle(page);
    const start = try Books.of(page);
    const memory = &(try scopeOf(page)).dom_memory;
    // Few copies between the two collections: most of the first one's dead wait when the second comes.
    try page.run("copies(150); young();");
    const first = memory.predicted;
    try page.run("copies(4); young();");
    errdefer std.debug.print("{d} bytes wait after the first collection, {d} after the second\n", .{ first, memory.predicted });
    try testing.expect(first >= 2 * 1024 * 1024 and memory.predicted <= ExternalMemory.step_bytes);
    // And a page that goes on and on never has more than two rounds, and what a collection of V8's own let live meanwhile.
    var most: usize = 0;
    for (0..8) |_| {
        try page.run("copies(150); young();");
        most = @max(most, (try Books.of(page)).nodes - start.nodes);
    }
    errdefer std.debug.print("{d} nodes at the most\n", .{most});
    try testing.expect(most <= 600 * nodes_of_a_copy);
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
    var start: Books = undefined;
    for (0..4) |round| {
        // The first round makes what stays.
        if (round == 1) {
            try settle(page);
            start = try Books.of(page);
        }
        // The dead of two documents wait, and one of them goes with its realm.
        try page.run(
            \\(() => {
            \\  const frame = document.body.appendChild(document.createElement('iframe')), theirs = frames[0].document, there = theirs.importNode(tree, true);
            \\  for (let i = 0; i < 70; i++) { copies(1); copies(1, there); theirs.createElement('p').attachShadow({ mode: 'open' }).append('text'); }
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
    try page.run("globalThis.kinds = (n) => { const all = []; for (let i = 0; i < n; i++) all.push([tree, other, small][i % 3].cloneNode(true), document.createElement('i')); }; kinds(420);");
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
