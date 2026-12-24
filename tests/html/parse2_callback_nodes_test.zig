//! What script makes and drops inside a listener or a timer goes as what it drops anywhere else (GitHub #680).
//!
//! Most of a page's script runs inside a callback: a listener, a timer, an animation frame, a message. There every lone node a
//! collection found dead was counted down by itself, queued as a tree of its own, freed by a slice of the queue and given back
//! to the heap, which made the next one: 3,922 instructions of `document.createElement('div')`, made and dropped, where an
//! inline script's cost 1,268, whose dead nodes go together and leave their storage to the next ones (node650). What may go
//! inside a callback did not decide that: a node made in the innermost callback is held by no frame below it
//! (runtime.gc.DeferredTeardown.madeInCallback). What this file pins:
//! - they go together there too: none is queued, and their storage is their document's next nodes';
//! - only those: a node made before the callback, or in the callback around it, waits as it did, and what its storage may be
//!   used for does not depend on which of them went first;
//! - so do the trees whose every node was made in it (GitHub #758); one with an older node in it is queued, and waits;
//! - what more there is of a node goes as before: listeners, observers, a document.
//!
//! The collections are the engine's own young ones: a collection that is asked for inside a callback is owed to the outermost
//! return (DeferredTeardown.oweRequestedCollection).

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = h.engine;
const Probes = @import("natural_collection.zig").Probes;

/// The books, for script to read in the middle of a callback: functions of the engine's, which are no binding.
const Books = struct {
    queue: *runtime.gc.DeferredTeardown,
    scope: *runtime.BrowserScope,
    alone: engine.BuiltinFunction = undefined,
    queued: engine.BuiltinFunction = undefined,
    asked: engine.BuiltinFunction = undefined,
    live: engine.BuiltinFunction = undefined,

    fn define(self: *Books, realm: runtime.Context) !void {
        self.alone = .{ .steps = freedAlone, .data = self };
        self.queued = .{ .steps = queuedTrees, .data = self };
        self.asked = .{ .steps = askedOfTheHeap, .data = self };
        self.live = .{ .steps = liveNodes, .data = self };
        try engine.defineBuiltinFunction(realm, "freedAlone", 0, &self.alone);
        try engine.defineBuiltinFunction(realm, "queuedTrees", 0, &self.queued);
        try engine.defineBuiltinFunction(realm, "askedOfTheHeap", 0, &self.asked);
        try engine.defineBuiltinFunction(realm, "liveNodes", 0, &self.live);
    }

    fn of(data: ?*anyopaque) *Books {
        return @ptrCast(@alignCast(data.?));
    }

    fn number(count: u64) runtime.JSValue {
        return runtime.JSValue.fromNumber(@floatFromInt(count));
    }

    fn freedAlone(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        return number(of(data).queue.books.freed_lone);
    }

    fn queuedTrees(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        return number(of(data).queue.books.queued);
    }

    fn askedOfTheHeap(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        return number(of(data).scope.slab.stats().total_allocated);
    }

    fn liveNodes(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        return number(h.dom.instance_bridge.entryCount(of(data).scope));
    }
};

const Fixture = struct {
    page: h.Page,
    probes: Probes = .{},
    books: Books,

    /// `self` stays where it is: the realm borrows its functions.
    fn open(self: *Fixture) !void {
        const page = try h.Page.open();
        errdefer page.close();
        self.* = .{ .page = page, .books = .{ .queue = &page.browser.agent_host.deferred_teardown, .scope = page.browser.scope } };
        const realm = page.browser.getRealm() orelse return error.NoRealm;
        try self.probes.define(realm);
        try self.books.define(realm);
        try page.run(helpers);
    }

    fn close(self: *Fixture) void {
        self.page.close();
    }

    /// `source`'s answer, which says "ok" or what is wrong.
    fn expectOk(self: *Fixture, source: []const u8) !void {
        const said = try engine.evaluateClassicScriptToString(self.page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
        defer testing.allocator.free(said);
        try testing.expectEqualStrings("ok", said);
    }
};

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const helpers =
    \\// A young collection of the engine's own: arrays that nobody keeps, until one has run.
    \\globalThis.collectYoung = () => { const at = minorCollections(); let last; while (minorCollections() === at) last = new Array(1 << 14).fill(0); return last.length; };
    \\// A member that returns to script, where what a collection found is let go of. Two values in turn: one that no element has
    \\// any more waits for a while among the last 256 of them (dom.attribute_values), and its record is in the figure.
    \\globalThis.returns = 0;
    \\globalThis.return_ = () => { document.body.title = ++returns % 2 ? 'one title' : 'the other'; };
    \\return_(); return_();
    \\globalThis.kinds = {
    \\  div: (d) => d.createElement('div'), span: (d) => d.createElement('span'), p: (d) => d.createElement('p'), li: (d) => d.createElement('li'),
    \\  text: (d) => d.createTextNode('a text longer than a word'), comment: (d) => d.createComment('a comment longer than a word'), fragment: (d) => d.createDocumentFragment(),
    \\};
    \\// Made in a frame of its own, so that no register of the caller's holds one.
    \\globalThis.make = (kind, n, d = document) => { const one = kinds[kind]; for (let i = 0; i < n; i++) one(d).nodeType; };
    \\for (const kind in kinds) make(kind, 2);
    \\// `work` in a listener's script.
    \\globalThis.inListener = (work) => { document.body.addEventListener('parse2', () => work(), { once: true }); document.body.dispatchEvent(new Event('parse2')); };
    \\globalThis.books = () => ({ alone: freedAlone(), queued: queuedTrees(), asked: askedOfTheHeap(), live: liveNodes() });
    \\globalThis.since = (then) => { const now = books(); for (const name in now) now[name] -= then[name]; return now; };
;

const round_size = 4000;

/// Three rounds in one callback, each of nodes made and dropped, a collection, and a return to script.
const rounds =
    \\globalThis.threeRounds = (kind) => {
    \\  const said = [];
    \\  for (let round = 0; round < 3; round++) { const then = books(); make(kind, 4000); collectYoung(); return_(); said.push(since(then)); }
    \\  globalThis.said = said;
    \\};
    \\globalThis.judge = () => {
    \\  const wrong = [];
    \\  said.forEach(({ alone, queued, asked, live }, round) => {
    \\    if (alone < 3900) wrong.push(`round ${round}: ${alone} freed alone`);
    \\    if (queued > 50) wrong.push(`round ${round}: ${queued} queued`);
    \\    if (live > 100) wrong.push(`round ${round}: ${live} live`);
    \\    // All but the newest of the round before were there to be written into.
    \\    if (round && asked > 1400) wrong.push(`round ${round}: ${asked} asked of the heap`);
    \\  });
    \\  return wrong.length ? wrong.join('; ') : 'ok';
    \\};
;

fn goTogether() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(rounds);
    var wrong = false;
    inline for (.{ "div", "text", "comment", "fragment" }) |kind| {
        try f.page.run("inListener(() => threeRounds('" ++ kind ++ "'));");
        f.expectOk("judge()") catch |err| {
            std.debug.print("{s} in a listener: {}\n", .{ kind, err });
            wrong = true;
        };
    }
    try testing.expect(!wrong);
}

test "parse2: nodes that a listener makes and drops go together at a return to its script, and leave their storage to its next ones" {
    try h.onFreshThread(goTogether);
}

fn inEveryCallback() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(rounds);
    var wrong = false;
    inline for (.{
        "setTimeout(() => { threeRounds('div'); done = true; }, 0);",
        "setTimeout(() => { Promise.resolve().then(() => { threeRounds('div'); done = true; }); }, 0);",
        "requestAnimationFrame(() => { threeRounds('div'); done = true; });",
        "{ const channel = new MessageChannel(); channel.port1.onmessage = () => { threeRounds('div'); channel.port1.close(); done = true; }; channel.port2.postMessage(0); }",
    }) |start| {
        try f.page.run("globalThis.done = false; " ++ start);
        const deadline: @import("give_up").Deadline = .default();
        while (true) {
            _ = try f.page.browser.runEventLoopBlocking(20);
            if (f.expectOk("done ? 'ok' : 'not yet'")) |_| break else |_| {}
            try deadline.check("a callback that makes and drops nodes");
        }
        f.expectOk("judge()") catch |err| {
            std.debug.print("{s}: {}\n", .{ start, err });
            wrong = true;
        };
    }
    try testing.expect(!wrong);
}

test "parse2: so they do in a timer, a promise's reaction, an animation frame and a message" {
    try h.onFreshThread(inEveryCallback);
}

/// A list of 41 nodes, copied and dropped, with a wrapper for its root alone.
const lists =
    \\globalThis.list = document.createElement('ul'); list.innerHTML = '<li class="row"><a href="#x">text</a><b>bold</b></li>'.repeat(8);
    \\kinds.list = () => list.cloneNode(true); make('list', 2);
    \\// Returns enough for all that a collection found.
    \\globalThis.letGo = () => { collectYoung(); for (let i = 0; i < 8; i++) return_(); };
;

fn treesToo() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(lists);
    try f.page.run(
        \\inListener(() => {
        \\  const said = [];
        \\  for (let round = 0; round < 3; round++) { const then = books(); make('list', 400); letGo(); said.push(since(then)); }
        \\  globalThis.said = said;
        \\});
    );
    // The one that a register held may wait for the next collection, and with it what that one finds.
    try f.expectOk("said.every(({ alone, queued, live }) => alone >= 398 && queued === 0 && live <= 82) ? 'ok' : JSON.stringify(said)");
    // All but the newest of the round before were there to be written into, 512 of a kind of five, and from the third round on
    // those too: a list's own element is made too seldom.
    try f.expectOk("said[1].asked < 8200 && said[2].asked < 1000 ? 'ok' : JSON.stringify(said)");
}

test "parse2: a tree that a listener makes and drops goes at once at a return to its script, and is never queued" {
    try h.onFreshThread(treesToo);
}

fn anOlderNodeInATree() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(lists);
    // Nodes that nothing in script ever named, made before the listener began, come into trees that it makes.
    try f.page.run(
        \\globalThis.before = books(); globalThis.older = [];
        \\for (let i = 0; i < 10; i++) older.push(document.createRange().createContextualFragment('<li>older <i>than the listener</i></li>'));
        \\inListener(() => {
        \\  const then = books();
        \\  (() => { for (let i = 0; i < 100; i++) { const copy = list.cloneNode(true); if (i % 10 === 5) copy.lastChild.append(older.pop()); } })();
        \\  letGo();
        \\  globalThis.said = since(then);
        \\});
    );
    // Those ten wait, with their four older nodes each at the least.
    try f.expectOk("said.queued === 10 && said.alone >= 88 && said.alone <= 90 && said.live >= 40 ? 'ok' : JSON.stringify(said)");
    try settle(&f);
    try f.expectOk("since(before).live <= 4 ? 'ok' : JSON.stringify(since(before))");
}

test "parse2: a tree with a node that is older than the listener is queued, and that node stands until no algorithm is below script" {
    try h.onFreshThread(anOlderNodeInATree);
}

fn olderOnesWait() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    // A thousand nodes made before the listener began, let go of inside it.
    try f.page.run("globalThis.before = books(); globalThis.kept = []; for (let i = 0; i < 1000; i++) kept.push(document.createElement('p'));");
    try f.page.run(
        \\inListener(() => {
        \\  kept = null;
        \\  const then = books();
        \\  make('div', 4000);
        \\  collectYoung();
        \\  return_();
        \\  globalThis.said = since(then);
        \\});
    );
    // Those of the callback went, and the older ones stood until no algorithm was below script.
    try f.expectOk("said.alone > 3900 && said.alone <= 4000 && said.live > -100 ? 'ok' : JSON.stringify(said)");
    // A full collection: they may have been old before the listener dropped them.
    try settle(&f);
    try f.page.run("globalThis.said = since(before);");
    try f.expectOk("said.live < 100 && said.alone > 4900 && said.queued < 50 ? 'ok' : JSON.stringify(said)");
}

test "parse2: a node made before the listener began waits until no algorithm is below script" {
    try h.onFreshThread(olderOnesWait);
}

fn aShareAReturn() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    // What one collection found goes in shares, one a return, and the page's next nodes have the storage of all of it.
    try f.page.run(
        \\inListener(() => {
        \\  const said = [];
        \\  make('div', 10000);
        \\  collectYoung();
        \\  for (let i = 0; i < 4; i++) { const then = books(); return_(); said.push(since(then)); }
        \\  const then = books(); make('div', 8000); said.push(since(then));
        \\  globalThis.said = said;
        \\});
    );
    try f.expectOk("said.slice(0, 2).every(({ alone }) => alone > 3000 && alone <= 4096) ? 'ok' : JSON.stringify(said)");
    try f.expectOk("said.slice(0, 4).reduce((sum, { alone }) => sum + alone, 0) > 9900 && said[3].alone < 100 ? 'ok' : JSON.stringify(said)");
    try f.expectOk("said[4].asked < 300 ? 'ok' : JSON.stringify(said)");
}

test "parse2: a return into a listener lets go of a share of what the collection found, and the next ones of the rest" {
    try h.onFreshThread(aShareAReturn);
}

fn eachItsOwnCallback() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(
        \\inListener(() => {
        \\  make('span', 2000);
        \\  const before = books();
        \\  document.body.addEventListener('inner', () => { make('div', 3000); collectYoung(); return_(); globalThis.inner = since(before); }, { once: true });
        \\  document.body.dispatchEvent(new Event('inner'));
        \\  return_();
        \\  globalThis.outer = since(before);
        \\});
    );
    // Inside the inner one its own alone, and back in the outer one those that one had made.
    try f.expectOk("inner.alone > 2900 && inner.alone <= 3000 ? 'ok' : JSON.stringify(inner)");
    try f.expectOk("outer.alone > 4900 && outer.alone <= 5000 && outer.queued < 50 ? 'ok' : JSON.stringify(outer)");
}

test "parse2: what a callback around the listener had made waits until script is back in that one, and goes there together" {
    try h.onFreshThread(eachItsOwnCallback);
}

fn storageOfOneCollection() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    // One collection finds a few nodes of the callback's and many that are older: the few go first, inside the callback, and the
    // many after it. The page's next ones are written into the many, as if all had gone at once.
    try f.page.run(
        \\make('li', 4000);
        \\inListener(() => { make('li', 20); collectYoung(); return_(); });
        \\return_();
        \\globalThis.then = books();
        \\make('li', 3000);
        \\globalThis.said = since(then);
    );
    try f.expectOk("said.asked < 100 ? 'ok' : JSON.stringify(said)");
}

test "parse2: the storage of what one collection found waits for the page's next nodes, whichever of it went inside a callback" {
    try h.onFreshThread(storageOfOneCollection);
}

/// Four thousand elements alike, one in thirty-seven something else, or with something more: node650's, in a listener.
const mixed =
    \\globalThis.kept = []; globalThis.inert = document.implementation.createHTMLDocument('');
    \\globalThis.odd = [
    \\  (d) => { d.id = 'x'; }, (d) => { d.append('text'); }, (d) => { kept.push(d); }, (d) => { d.onclick = () => {}; }, (d) => { d.style.color = 'red'; },
    \\  (d) => { d.classList.add('a'); }, (d) => { d.attachShadow({ mode: 'open' }); }, (d) => { document.createElement('section').append(d); },
    \\  () => { document.createElement('section'); }, () => { inert.createElement('div'); }, () => { document.createElement('button').validity; },
    \\  () => { document.createTextNode('t'); }, () => { document.createElement('notatag'); }, () => { document.createDocumentFragment().append(document.createElement('div')); },
    \\  () => { document.implementation.createHTMLDocument('a').createElement('p'); }, (d) => { new MutationObserver(() => {}).observe(d, { attributes: true }); },
    \\  (d) => { new IntersectionObserver(() => {}).observe(d); }, () => { document.createRange().selectNodeContents(document.createElement('div')); },
    \\];
    \\globalThis.round = () => { for (let i = 0; i < 4000; i++) { const d = document.createElement('div'); if (i % 37 === 0) odd[(i / 37) % odd.length](d); } };
    \\globalThis.mixedRound = () => inListener(() => { round(); collectYoung(); return_(); round(); collectYoung(); return_(); });
;

fn settle(f: *Fixture) !void {
    try f.page.collect();
    const deadline: @import("give_up").Deadline = .default();
    while (!f.books.queue.isEmpty()) {
        _ = try f.page.browser.runEventLoopBlocking(20);
        try deadline.check("the queue of dead trees to empty");
    }
}

fn othersAmongThem() !void {
    var f: Fixture = undefined;
    try f.open();
    defer f.close();
    try f.page.run(mixed);
    // The first two make what stays: a style engine's tables, a name's record, the list of the body's listeners.
    try f.page.run("mixedRound(); mixedRound(); kept.length = 0;");
    try settle(&f);
    const live = h.dom.instance_bridge.entryCount(f.books.scope);
    const memory = f.books.scope.dom_memory.held();
    const counts = h.dom.refcount.documentCounts((try f.page.node("document")).instance()).?;
    const referencing = counts.referencing_nodes;
    const roots = counts.foreign_roots;
    const holds = counts.foreign_holds;
    for (0..2) |_| {
        try f.page.run("mixedRound();");
        try f.expectOk("kept.length > 5 && kept.every((d) => d.outerHTML === '<div></div>' && d.ownerDocument === document) ? 'ok' : 'kept ' + kept.length");
        try f.page.run("kept.length = 0;");
        try settle(&f);
        errdefer std.debug.print("live {d} -> {d}, memory {d} -> {d}\n", .{ live, h.dom.instance_bridge.entryCount(f.books.scope), memory, f.books.scope.dom_memory.held() });
        try testing.expectEqual(live, h.dom.instance_bridge.entryCount(f.books.scope));
        try testing.expectEqual(memory, f.books.scope.dom_memory.held());
        try testing.expectEqual(referencing, counts.referencing_nodes);
        try testing.expectEqual(roots, counts.foreign_roots);
        try testing.expectEqual(holds, counts.foreign_holds);
    }
}

test "parse2: among the nodes of a listener, what is more than a lone node goes as it went, and every figure is as before" {
    try h.onFreshThread(othersAmongThem);
}
