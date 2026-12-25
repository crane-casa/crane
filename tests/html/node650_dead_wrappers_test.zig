//! A node whose wrapper is gone is freed as one that never had one, and a lone one at the safe
//! point that lets its wrapper's reference go (GitHub #650).
//!
//! An element script makes, looks at and drops cost 3,900 instructions after its last use, of
//! 13,200 for the whole of its life (Chrome: 640 of 1,630): a queue item, a walk to weigh a tree of
//! one node, two more to free it, and the whole destruction chain, because it once had a wrapper.
//! Nothing in that chain is for a node that had one: dom.plain_teardown lists every step and the
//! word of the node that says when it matters. One needed a mark of its own, the observers that
//! hold their targets weakly.
//!
//! What this file pins:
//! - every kind of element whose type has nothing to end is freed the plain way after a wrapper, and
//!   without the queue when it is alone;
//! - what else is true of a node is found: a target of an intersection or a resize observer is told
//!   of, a listener, a style object, a class list, a custom element go with their nodes, and a tree
//!   goes by the queue;
//! - the figure the engine is told is what it was, and a document waits for its lone nodes as for
//!   any detached tree.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");

const plain_teardown = dom.plain_teardown;
const Word = plain_teardown.Word;
const NodeBase = dom.NodeBase;

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return &page.browser.agent_host.deferred_teardown;
}

fn booksOf(page: h.Page) runtime.gc.DeferredTeardown.Books {
    return queueOf(page).books;
}

fn liveNodes(page: h.Page) usize {
    return dom.instance_bridge.entryCount(page.browser.scope);
}

/// Every collection's dead wrappers let go of, and what that left freed.
fn settle(page: h.Page) !void {
    try page.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (queueOf(page).isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

/// Element types whose every level has nothing to end, `make` making one, and its nodes: itself and
/// what it was made with.
const Kind = struct { make: []const u8, nodes: usize = 1 };

const plain_kinds = [_]Kind{
    .{ .make = "document.createElement('div')" },
    .{ .make = "document.createElement('span')" },
    .{ .make = "document.createElement('p')" },
    .{ .make = "document.createElement('a')" },
    .{ .make = "document.createElement('li')" },
    .{ .make = "document.createElement('table')" },
    .{ .make = "document.createElement('td')" },
    .{ .make = "document.createElement('h1')" },
    .{ .make = "document.createElement('section')" },
    .{ .make = "document.createElement('label')" },
    .{ .make = "document.createElement('button')" },
    .{ .make = "document.createElement('select')" },
    .{ .make = "document.createElement('notatag')" },
    .{ .make = "document.createTextNode('t')" },
    .{ .make = "document.createTextNode('a text that is longer than the node has room for in its own words')" },
    .{ .make = "document.createComment('a comment longer than the node has room for in its own words')" },
};

fn aloneAndDropped() !void {
    const page = try h.Page.open();
    defer page.close();
    var source: [512]u8 = undefined;
    for (plain_kinds) |kind| {
        try settle(page);
        const live = liveNodes(page);
        const memory = page.browser.scope.dom_memory.held();
        const before = booksOf(page);
        try page.run(try std.fmt.bufPrint(&source, "(() => {{ for (let i = 0; i < 300; i++) {s}.nodeType; }})();", .{kind.make}));
        try settle(page);
        const after = booksOf(page);
        errdefer std.debug.print("{s}: live {d} -> {d}, freed {d}, plain {d}, alone {d}, queued {d}\n", .{ kind.make, live, liveNodes(page), after.freed_nodes - before.freed_nodes, after.freed_plain - before.freed_plain, after.freed_lone - before.freed_lone, after.queued - before.queued });
        try testing.expectEqual(live, liveNodes(page));
        try testing.expectEqual(memory, page.browser.scope.dom_memory.held());
        try testing.expectEqual(@as(u64, 300), after.freed_nodes - before.freed_nodes);
        try testing.expectEqual(@as(u64, 300), after.freed_plain - before.freed_plain);
        try testing.expectEqual(@as(u64, 300), after.freed_lone - before.freed_lone);
        try testing.expectEqual(before.queued, after.queued);
    }
}

test "node650: a lone node script made and looked at is freed where its wrapper's reference goes, never queued" {
    try h.onFreshThread(aloneAndDropped);
}

fn expectOk(page: h.Page, source: []const u8) !void {
    const said = try engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// A page's own loop: six thousand elements alike, one in each few dozen something else, or something more.
const alike_but =
    \\globalThis.odd = [
    \\  (d) => { d.id = 'x'; }, (d) => { d.append('text'); }, (d) => { kept.push(d); }, (d) => { d.onclick = () => {}; }, (d) => { d.style.color = 'red'; },
    \\  (d) => { d.classList.add('a'); }, (d) => { if (d.localName !== 'a') d.attachShadow({ mode: 'open' }); }, (d) => { document.createElement('section').append(d); },
    \\  () => { document.createElement('section'); }, () => { document.createElement('article'); }, () => { inert.createElement('div'); }, () => { document.createElement('button').validity; },
    \\  () => { document.createElement('button'); }, () => { document.createTextNode('t'); }, () => { document.createElement('notatag'); }, () => { document.createDocumentFragment().append(document.createElement('div')); },
    \\];
    \\globalThis.round = (name) => { for (let i = 0; i < 6000; i++) { const d = document.createElement(name); if (i % 37 === 0) odd[(i / 37) % odd.length](d); } };
;

fn aRunWithOthersInIt() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.kept = []; globalThis.inert = document.implementation.createHTMLDocument(''); for (const d of [document, inert]) for (const name of ['div', 'a', 'section', 'article', 'button']) { d.createElement(name); d.createElement(name); }");
    try page.run(alike_but);
    // An `a` keeps the object of a [SameObject] attribute in its State, a div nothing.
    for ([_][]const u8{ "round('div');", "round('a');" }) |round| {
        // The first makes what stays: a style engine's tables, a name's record.
        try page.run(round);
        try page.run("kept.length = 0;");
        try settle(page);
        const live = liveNodes(page);
        const memory = page.browser.scope.dom_memory.held();
        const counts = dom.refcount.documentCounts((try page.node("document")).instance()).?;
        const referencing = counts.referencing_nodes;
        const roots = counts.foreign_roots;
        const holds = counts.foreign_holds;
        for (0..3) |_| {
            const before = booksOf(page);
            try page.run(round);
            try settle(page);
            // Those script keeps stand, whole.
            try expectOk(page, "kept.length > 5 && kept.every((d) => d.localName.length < 4 && d.outerHTML === '<' + d.localName + '></' + d.localName + '>') ? 'ok' : 'kept ' + kept.length");
            try testing.expect(liveNodes(page) > live and booksOf(page).freed_lone - before.freed_lone > 5500);
            // One in thirty-seven is something else, and the one after it is asked for itself again.
            try testing.expect(booksOf(page).freed_alike - before.freed_alike > 5000);
            try page.run("kept.length = 0;");
            try settle(page);
            errdefer std.debug.print("{s} live {d} -> {d}, memory {d} -> {d}\n", .{ round, live, liveNodes(page), memory, page.browser.scope.dom_memory.held() });
            try testing.expectEqual(live, liveNodes(page));
            try testing.expectEqual(memory, page.browser.scope.dom_memory.held());
            try testing.expectEqual(referencing, counts.referencing_nodes);
            try testing.expectEqual(roots, counts.foreign_roots);
            try testing.expectEqual(holds, counts.foreign_holds);
        }
    }
}

test "node650: a run of dead elements alike is freed as one, and each among them that is not by itself" {
    try h.onFreshThread(aRunWithOthersInIt);
}

/// A frame's turn as far as the intersection observers of `page` are asked: they queue their news, and the task that tells it waits.
fn askIntersections(page: h.Page) !void {
    dom.update_the_rendering.run(.intersection_observations, (try page.node("document")).instance(), .{ .timestamp_ns = 0 });
}

/// The news that the intersection observers of `page` have queued is told. An IntersectionObserverEntry holds its target from the frame that
/// made it (Intersection Observer 2.2, `target`) until script has let go of it, or never saw it.
fn newsIsTold(page: h.Page) !void {
    const document = (try page.node("document")).instance();
    const deadline = give_up.Deadline.default();
    while (dom.document_internals.intersectionObserverTaskQueued(document)) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

/// The words that refuse `node` once its wrapper is gone, which script must have let go of.
fn refusedAfterWrap(page: h.Page, node: *NodeBase) !plain_teardown.Words {
    // Counted, so the node outlives its wrapper's collection.
    dom.refcount.holderRef(node);
    // As `h.Page.collect`, whose turn of the event loop may end where a frame's did (GitHub #1221): by hand here, so that it is so each time.
    try page.run("TestUtils.gc();");
    try askIntersections(page);
    try newsIsTold(page);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try testing.expect(node.wrapper.isEmpty());
    try testing.expectEqual(@as(u32, 1), dom.refcount.count(node));
    var words = plain_teardown.refusedBy(node);
    try testing.expect(words.contains(.counts));
    words.remove(.counts);
    dom.refcount.holderDeref(node);
    return words;
}

const Marked = struct {
    /// Makes `globalThis.node`, and may keep other things in `globalThis.also`.
    script: []const u8,
    /// What refuses it once its wrapper is gone; null for nothing.
    word: ?Word,
};

const marked = [_]Marked{
    .{ .script = "globalThis.node = document.createElement('div');", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); node.id = 'a'; node.setAttribute('data-x', 'a value longer than sixteen bytes');", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); node.setAttribute('style', 'color: red');", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new IntersectionObserver(() => {}); also.observe(node);", .word = .flags },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new ResizeObserver(() => {}); also.observe(node);", .word = .flags },
    // One that nobody observes any more is as if nobody had, and one that somebody still does is not.
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new IntersectionObserver(() => {}); also.observe(node); also.observe(node); also.unobserve(node);", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new ResizeObserver(() => {}); also.observe(node); also.observe(node, { box: 'border-box' }); also.unobserve(node); also.unobserve(node);", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new ResizeObserver(() => {}); also.observe(document.body); also.observe(node); also.disconnect();", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new IntersectionObserver(() => {}); also.observe(node); also.disconnect();", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = [new ResizeObserver(() => {}), new IntersectionObserver(() => {})]; for (const o of also) o.observe(node); also[0].unobserve(node);", .word = .flags },
    // More than are counted.
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = Array.from({ length: 9 }, () => new ResizeObserver(() => {})); for (const o of also) o.observe(node); for (const o of also) o.disconnect();", .word = .flags },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new MutationObserver(() => {}); also.observe(node, { attributes: true });", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); globalThis.also = new MutationObserver(() => {}); also.observe(node, { attributes: true }); node.nonce = 'n';", .word = .rare },
    .{ .script = "globalThis.node = document.createElement('div'); node.addEventListener('click', () => {});", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); node.onclick = () => {};", .word = null },
    .{ .script = "globalThis.node = document.createElement('div'); node.onclick = () => {}; node.nonce = 'n';", .word = .rare },
    .{ .script = "globalThis.node = document.createElement('div'); node.attachShadow({ mode: 'open' });", .word = .rare },
    // One of a name that nobody has defined is as any other (GitHub #1104), and one that has its class is not.
    .{ .script = "globalThis.node = document.createElement('x-node650');", .word = null },
    .{ .script = "customElements.define('x-made650', class extends HTMLElement {}); globalThis.node = document.createElement('x-made650');", .word = .flags },
};

fn marksOutliveTheWrapper() !void {
    const page = try h.Page.open();
    defer page.close();
    for (marked) |case| {
        try page.run(case.script);
        const node = try page.node("node");
        try page.run("globalThis.node = null;");
        errdefer std.debug.print("of: {s}\n", .{case.script});
        const words = try refusedAfterWrap(page, node);
        errdefer {
            std.debug.print("{s} refused by:", .{case.script});
            var it = words.iterator();
            while (it.next()) |word| std.debug.print(" {s}", .{@tagName(word)});
            std.debug.print("\n", .{});
        }
        if (case.word) |word| try testing.expect(words.contains(word)) else try testing.expectEqual(@as(usize, 0), words.count());
        try page.run("globalThis.also = null;");
        try settle(page);
    }
}

test "node650: what is true of a node beside its wrapper is still marked when the wrapper is gone" {
    try h.onFreshThread(marksOutliveTheWrapper);
}

fn newsHoldsItsTarget() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.told = 0; globalThis.also = new IntersectionObserver((news) => { told += news.length; }); globalThis.node = document.createElement('div');");
    const node = try page.node("node");
    dom.refcount.holderRef(node);
    try page.run("also.observe(node); node = null;");
    try askIntersections(page);
    // Nothing else has it: not the observer, which observes it weakly, nor script. (The news names its wrapper to the collector too.)
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try testing.expect(dom.refcount.count(node) > 1);
    // Told, it is let go of with what the callback was given.
    try newsIsTold(page);
    try expectOk(page, "told === 1 ? 'ok' : String(told)");
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try testing.expect(node.wrapper.isEmpty());
    try testing.expectEqual(@as(u32, 1), dom.refcount.count(node));
    dom.refcount.holderDeref(node);
}

test "node650: what an intersection observer has to say holds its target until it is told" {
    try h.onFreshThread(newsHoldsItsTarget);
}

/// The Browser's observers of `list` that observe something.
fn observing(page: h.Page, comptime list: runtime.BrowserScope.Table) !usize {
    const document = (try page.node("document")).instance();
    const observers = dom.browser_object_lists.existing(document, list) orelse return 0;
    return observers.slice().len;
}

fn observersAreTold() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.io = new IntersectionObserver(() => {});
        \\globalThis.ro = new ResizeObserver(() => {});
        \\(() => {
        \\  for (let i = 0; i < 20; i++) { io.observe(document.createElement('div')); ro.observe(document.createElement('div')); }
        \\})();
    );
    try testing.expectEqual(@as(usize, 1), try observing(page, .intersection_observers));
    try testing.expectEqual(@as(usize, 1), try observing(page, .resize_observers));
    const live = liveNodes(page);
    try settle(page);
    // Forty targets gone, and each observer told so: neither observes anything, so neither keeps
    // itself alive.
    try testing.expectEqual(live - 40, liveNodes(page));
    try testing.expectEqual(@as(usize, 0), try observing(page, .intersection_observers));
    try testing.expectEqual(@as(usize, 0), try observing(page, .resize_observers));
}

test "node650: an observer hears that its targets are gone, wrapped once or not" {
    try h.onFreshThread(observersAreTold);
}

fn treesOfTheirOwn() !void {
    const page = try h.Page.open();
    defer page.close();
    try settle(page);
    const live = liveNodes(page);
    const before = booksOf(page);
    // Each a tree of three, every node of it looked at. (One append a node: an append of two makes a
    // fragment of its own, which the queue sees too.)
    try page.run("(() => { for (let i = 0; i < 100; i++) { const ul = document.createElement('ul'); ul.appendChild(document.createElement('li')); ul.appendChild(document.createTextNode('x')); ul.firstChild.nodeType; } })();");
    try settle(page);
    const after = booksOf(page);
    try testing.expectEqual(live, liveNodes(page));
    try testing.expectEqual(@as(u64, 300), after.freed_nodes - before.freed_nodes);
    try testing.expectEqual(@as(u64, 300), after.freed_plain - before.freed_plain);
    try testing.expectEqual(@as(u64, 100), after.freed_lone - before.freed_lone);
    try testing.expectEqual(@as(u64, 0), after.queued - before.queued);
}

test "node650: a tree of nodes script looked at goes the plain way, with the last of their wrappers" {
    try h.onFreshThread(treesOfTheirOwn);
}

fn theDocumentWaits() !void {
    const page = try h.Page.open();
    defer page.close();
    try settle(page);
    const live = liveNodes(page);
    // A document no script holds, whose only holders are elements made in it: it lives until the
    // last of them goes, and goes then.
    try page.run("globalThis.kept = (() => { const other = document.implementation.createHTMLDocument('t'); const list = []; for (let i = 0; i < 10; i++) list.push(other.createElement('div')); return list; })();");
    try settle(page);
    try testing.expect(liveNodes(page) > live + 10);
    try page.run("kept.length = 1;");
    try settle(page);
    try testing.expect(liveNodes(page) > live + 1);
    try page.run("if (kept[0].ownerDocument.title !== 't') throw new Error(kept[0].ownerDocument.title); kept.length = 0;");
    try settle(page);
    try testing.expectEqual(live, liveNodes(page));
}

test "node650: a document goes with the last lone node that named it" {
    try h.onFreshThread(theDocumentWaits);
}

fn insideACallback() !void {
    const page = try h.Page.open();
    defer page.close();
    try settle(page);
    const live = liveNodes(page);
    const before = booksOf(page);
    // A listener's script, which a DOM algorithm called: what it drops is let go of and freed by the
    // rules of a callback, and the rest when no algorithm is left.
    try page.run(
        \\document.body.addEventListener('node650', () => {
        \\  (() => { for (let i = 0; i < 400; i++) document.createElement('div').nodeType; })();
        \\  TestUtils.gc();
        \\  document.body.nodeType;
        \\});
        \\document.body.dispatchEvent(new Event('node650'));
    );
    try settle(page);
    const after = booksOf(page);
    try testing.expectEqual(live, liveNodes(page));
    try testing.expectEqual(@as(u64, 400), after.freed_nodes - before.freed_nodes);
}

test "node650: elements a listener made and dropped are all freed" {
    try h.onFreshThread(insideACallback);
}

/// A native walk that holds the agent's teardowns while a collection finds fifty lone nodes dead.
const Walk = struct {
    page: h.Page,
    before: runtime.gc.DeferredTeardown.Books = .{},
    after: runtime.gc.DeferredTeardown.Books = .{},
    /// Live nodes when the hold ended.
    live: usize = 0,

    fn run(data: ?*anyopaque) void {
        const self: *Walk = @ptrCast(@alignCast(data.?));
        const realm = self.page.browser.getRealm() orelse return;
        const agent = self.page.browser.getAgent() orelse return;
        self.before = booksOf(self.page);
        {
            const hold = engine.holdTeardowns(realm);
            defer hold.release();
            engine.requestGarbageCollection(agent);
        }
        self.after = booksOf(self.page);
        self.live = liveNodes(self.page);
    }
};

fn atAWalksEnd() !void {
    const page = try h.Page.open();
    defer page.close();
    try settle(page);
    const live = liveNodes(page);
    try page.run("globalThis.keep = []; for (let i = 0; i < 50; i++) keep.push(document.createElement('div'));");
    try page.run("globalThis.keep = null;");
    var walk: Walk = .{ .page = page };
    try engine.runInRealm(page.browser.getRealm() orelse return error.NoRealm, Walk.run, &walk);
    // Let go of, and still there: the walk's caller may have one in hand.
    try testing.expectEqual(live + 50, walk.live);
    try testing.expectEqual(walk.before.freed_lone, walk.after.freed_lone);
    try testing.expectEqual(@as(u64, 50), walk.after.queued - walk.before.queued);
    try settle(page);
    try testing.expectEqual(live, liveNodes(page));
}

test "node650: the end of a walk that held the teardowns frees nothing: what its collection found dead is queued" {
    try h.onFreshThread(atAWalksEnd);
}
