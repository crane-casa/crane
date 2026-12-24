//! Lane dm2 (batch A of tmp/plans/dom-memory-figure-design.md, the host
//! side): the figure a Browser tells its window agent's engine about its DOM
//! is what is counted LESS the trees decided dead
//! (runtime.BrowserScope.dom_memory: `live` = `held()` - `dying`).
//!
//! V8 sets its next limit from what it is told is alive. The figure was a
//! counter that fell only at a node's free, and a dead tree is freed in
//! slices after it was decided dead, so V8 was told the dead were alive: on
//! a script that drops 400,000 divs in one task the counter held 6.0, 14.9
//! and 27.2 MB at its three full collections, of which 5.6, 14.3 and 26.8 MB
//! were trees already queued, and V8 set its limits to 20.7, 33.5 and 44 MB
//! (lane dm1, server1, main 929bcfca883). Both browsers give their collector
//! survivors only (Blink: V8 reads its C++ heap's marked bytes; WebKit: a
//! full collection zeroes the extra-memory sum and each visited wrapper adds
//! what it keeps - runtime.gc.ExternalMemory.dying has the sources).
//!
//! A tree's bytes leave the figure where the counts queue it
//! (dom.refcount_teardown.settle: the walk that weighs it also sums them),
//! come off the counter as its slices free them, and go back into the figure
//! when the tree is held again. The engine-less half - the queue and the
//! figure with a counter standing in for a tree - is
//! tests/runtime/dm2_dying_figure_test.zig.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const interfaces = @import("interfaces");
const give_up = @import("give_up");

/// A binding call and its return to script, the safe point that tells the engine the figure - of a member with a DOM
/// algorithm: `document.body` and the other direct members (engines/v8 direct_members.zig) read the node alone, end no
/// algorithm and tell nothing.
const a_binding_exit = "document.normalize();";

const DeferredTeardown = runtime.gc.DeferredTeardown;
const ExternalMemory = runtime.gc.ExternalMemory;

fn instanceOf(node: *dom.NodeBase) !*runtime.Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return error.NotANode));
}

fn memoryOf(page: h.Page) *ExternalMemory {
    return &page.browser.scope.dom_memory;
}

fn queueOf(page: h.Page) *DeferredTeardown {
    return &page.browser.agent_host.deferred_teardown;
}

/// One event loop turn: the deferred teardown's slices run between tasks.
fn turn(page: h.Page) !void {
    _ = try page.browser.runEventLoopBlocking(20);
}

/// Turns of the event loop - at least one - until the deferred teardown's
/// queue is empty: every queued tree freed. A turn is 20 ms of real time,
/// and its slices are a share of it (event_loop.zig runDeferredTeardown), so
/// HOW MANY turns that takes is the host's load: two fixed turns freed the
/// 2,101-node tree's five slices in 0.8-1.7 s at rest and left some unrun
/// once beside a gate on chat2 (21.7 s, 2026-11-19). The wait is on the
/// queue; the deadline only stops a test whose queue never empties.
fn turnUntilFreed(page: h.Page) !void {
    const queue = queueOf(page);
    const deadline = give_up.Deadline.default();
    try turn(page);
    while (!queue.isEmpty()) {
        if (deadline.expired()) return error.TestConditionNeverCame;
        try turn(page);
    }
}

/// A detached tree of 2,101 nodes that only a native hold keeps: a section
/// with 700 `<p><b>x</b></p>` in it, parsed and never wrapped, removed from
/// its parent while `held` - its first p - is held. Everything else the
/// removal left (the parser's fragment) is freed: the queue is empty and
/// nothing is dying. Ending the hold (dom.refcount.holderDeref) queues
/// exactly this tree.
const HeldTree = struct {
    host: *dom.NodeBase,
    root: *dom.NodeBase,
    held: *dom.NodeBase,
    root_instance: *runtime.Instance,
    root_generation: u64,

    const nodes: usize = nodesOf(700);

    /// The nodes of the section with `ps` p's in it.
    fn nodesOf(ps: usize) usize {
        return 1 + ps * 3;
    }

    fn make(page: h.Page, per_p: []const u8) !HeldTree {
        return makeOf(page, 700, per_p);
    }

    /// The section with `ps` p's in it.
    fn makeOf(page: h.Page, comptime ps: usize, per_p: []const u8) !HeldTree {
        try page.run(std.fmt.comptimePrint("globalThis.host = document.createElement('div'); host.innerHTML = '<section>' + '<p><b>x</b></p>'.repeat({d}) + '</section>';", .{ps}));
        if (per_p.len != 0) {
            // What `per_p` makes of each p (its wrapper, a rare block) while
            // script holds the tree; the wrappers go with the collections.
            try page.run(per_p);
            try page.collect();
            try turn(page);
        }
        const host = try page.node("host");
        const root = host.firstChild() orelse return error.NoChild;
        const held = root.firstChild() orelse return error.NoChild;
        dom.refcount.holderRef(held);
        errdefer dom.refcount.holderDeref(held);
        try page.run("host.innerHTML = '';");
        try page.collect();
        try turnUntilFreed(page);
        try testing.expect(!root.rc_flags.garbage);
        try testing.expect(root.parent_node == null);
        try testing.expect(queueOf(page).isEmpty());
        try testing.expectEqual(@as(usize, 0), memoryOf(page).dying);
        const root_instance = try instanceOf(root);
        return .{
            .host = host,
            .root = root,
            .held = held,
            .root_instance = root_instance,
            .root_generation = runtime.SlabAllocator.generationOf(root_instance),
        };
    }

    fn freed(self: HeldTree) bool {
        return runtime.SlabAllocator.generationOf(self.root_instance) != self.root_generation;
    }
};

fn aTreesBytesThroughItsLife() !void {
    const page = try h.Page.open();
    defer page.close();
    const tree = try HeldTree.make(page, "");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const books = dom.refcount_teardown.booksOf(tree.host) orelse return error.NoAgent;

    // Alive: all of it is in the figure.
    const alive = memory.live;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);
    try testing.expectEqual(HeldTree.nodes, measure.nodes);
    // At least a slab slot and a NodeBase a node.
    try testing.expect(measure.bytes >= HeldTree.nodes * (runtime.SlabAllocator.slot_bytes + @sizeOf(dom.NodeBase)));
    const queued_bytes_before = books.queued_bytes;

    // QUEUED: its last hold ends, the counts queue it, and its bytes leave
    // the figure there. Nothing is freed: the counter still holds them.
    dom.refcount.holderDeref(tree.held);
    try testing.expect(tree.root.rc_flags.garbage);
    try testing.expect(!tree.freed());
    try testing.expectEqual(HeldTree.nodes, queue.pendingNodes());
    try testing.expectEqual(measure.bytes, memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);
    try testing.expectEqual(alive, memory.held());
    try testing.expectEqual(queued_bytes_before + measure.bytes, books.queued_bytes);

    // EACH SLICE: what it frees comes off the counter and the dying bytes;
    // the figure does not move - these nodes left it when they were queued.
    var slices: usize = 0;
    var last_dying = memory.dying;
    while (!queue.isEmpty()) : (slices += 1) {
        const freed_nodes = queue.runSlice(DeferredTeardown.slice_budget);
        try testing.expect(freed_nodes != 0 and freed_nodes <= DeferredTeardown.slice_budget);
        try testing.expectEqual(alive - measure.bytes, memory.live);
        try testing.expect(memory.dying < last_dying);
        try testing.expectEqual(alive - measure.bytes + memory.dying, memory.held());
        last_dying = memory.dying;
        try testing.expect(slices < 16);
    }
    // 2,101 nodes at 512 a slice: never in one.
    try testing.expect(slices >= 5);

    // FREED: nothing is dying, and the counter is the figure again. The sum
    // was exact for this tree: plain parsed nodes hold nothing a walk of
    // their NodeBases cannot see.
    try testing.expect(tree.freed());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);
    try testing.expectEqual(memory.live, memory.held());
}

test "a tree's bytes leave the figure where it is queued, come off the counter slice by slice, and are gone when it is freed" {
    try h.onFreshThread(aTreesBytesThroughItsLife);
}

fn aTreeQueuedTwiceIsCountedOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    const tree = try HeldTree.make(page, "");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const books = dom.refcount_teardown.booksOf(tree.host) orelse return error.NoAgent;
    const alive = memory.live;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);

    // Queued once.
    dom.refcount.holderDeref(tree.held);
    try testing.expectEqual(measure.bytes, memory.dying);
    try testing.expectEqual(@as(usize, 1), queue.len());

    // Held again before its slice (a holder the counts did not see: a
    // resurrection): its item leaves the queue and its bytes are back.
    const resurrections = books.resurrections;
    dom.refcount.holderRef(tree.held);
    try testing.expect(!tree.root.rc_flags.garbage);
    try testing.expectEqual(resurrections + 1, books.resurrections);
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive, memory.live);
    try testing.expect(queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), queue.pendingNodes());

    // Queued a second time: one item, its bytes once.
    dom.refcount.holderDeref(tree.held);
    try testing.expect(tree.root.rc_flags.garbage);
    try testing.expectEqual(@as(usize, 1), queue.len());
    try testing.expectEqual(HeldTree.nodes, queue.pendingNodes());
    try testing.expectEqual(measure.bytes, memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);
    try testing.expectEqual(alive, memory.held());

    try turnUntilFreed(page);
    try testing.expect(tree.freed());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);
}

test "a tree queued twice is counted once" {
    try h.onFreshThread(aTreeQueuedTwiceIsCountedOnce);
}

fn aTreeRescuedBeforeItsFreeLeavesTheDyingBytes() !void {
    const page = try h.Page.open();
    defer page.close();
    const tree = try HeldTree.make(page, "");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const alive = memory.live;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);

    dom.refcount.holderDeref(tree.held);
    try testing.expect(tree.root.rc_flags.garbage);
    try testing.expectEqual(alive - measure.bytes, memory.live);

    // A native insertion in the same task links it under a live parent: it
    // is alive again, at once - nothing of it is dying, all of it is in the
    // figure, and no item waits to free it.
    _ = try interfaces.Node.call_appendChild(try instanceOf(tree.host), tree.root_instance);
    try testing.expect(!tree.root.rc_flags.garbage);
    try testing.expect(tree.root.parent_node == tree.host);
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive, memory.live);
    try testing.expect(queue.isEmpty());

    try turn(page);
    try testing.expect(!tree.freed());
    try testing.expectEqual(alive, memory.live);
    try testing.expectEqual(alive, memory.held());
}

test "a tree rescued before its free leaves the dying bytes and is back in the figure" {
    try h.onFreshThread(aTreeRescuedBeforeItsFreeLeavesTheDyingBytes);
}

fn aTreeRescuedAfterSomeSlicesKeepsWhatIsLeft() !void {
    const page = try h.Page.open();
    defer page.close();
    const tree = try HeldTree.make(page, "");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const alive = memory.live;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);

    dom.refcount.holderDeref(tree.held);
    // One slice frees 512 of its nodes, leaves first, from the end.
    try testing.expectEqual(DeferredTeardown.slice_budget, queue.runSlice(DeferredTeardown.slice_budget));
    try testing.expect(!queue.isEmpty());
    const left = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);
    try testing.expectEqual(HeldTree.nodes - DeferredTeardown.slice_budget, left.nodes);
    try testing.expectEqual(left.bytes, memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);

    // Its root is held again: what is left of it is alive, and counted so.
    dom.refcount.holderRef(tree.root);
    try testing.expect(!tree.root.rc_flags.garbage);
    try testing.expect(queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - measure.bytes + left.bytes, memory.live);
    try testing.expectEqual(memory.live, memory.held());

    // Released: the rest is queued with the rest's bytes, and freed.
    dom.refcount.holderDeref(tree.root);
    try testing.expectEqual(left.bytes, memory.dying);
    try testing.expectEqual(left.nodes, queue.pendingNodes());
    try testing.expectEqual(alive - measure.bytes, memory.live);
    try turnUntilFreed(page);
    try testing.expect(tree.freed());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);
}

test "a tree rescued after some of its slices keeps what is left of it in the figure, and the rest dies once" {
    try h.onFreshThread(aTreeRescuedAfterSomeSlicesKeepsWhatIsLeft);
}

fn theSumIsAFloorForATreeWithRareBlocks() !void {
    const page = try h.Page.open();
    defer page.close();
    // Each p's attributeStyleMap makes its element a rare block, which the
    // element's type counts and frees - a walk of NodeBases does not see it.
    // (Its classList makes none any more: GitHub #945.)
    const tree = try HeldTree.make(page, "for (const p of host.querySelectorAll('p')) void p.attributeStyleMap;");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const alive = memory.live;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);

    dom.refcount.holderDeref(tree.held);
    try testing.expectEqual(measure.bytes, memory.dying);
    try testing.expectEqual(alive - measure.bytes, memory.live);

    // The frees take more than the sum: the figure only ever falls while
    // the tree is freed, and nothing is given back at the end.
    var last = memory.live;
    while (!queue.isEmpty()) {
        _ = queue.runSlice(DeferredTeardown.slice_budget);
        try testing.expect(memory.live <= last);
        last = memory.live;
    }
    try testing.expect(tree.freed());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    const unsummed = (alive - measure.bytes) - memory.live;
    // 700 rare blocks of one field: 16 bytes each at least, and a small
    // share of the tree.
    try testing.expect(unsummed >= 700 * 16);
    try testing.expect(unsummed * 10 < measure.bytes);
}

test "the bytes summed at the queueing are a floor: what an element's type counts beside its node comes off the figure at its free" {
    try h.onFreshThread(theSumIsAFloorForATreeWithRareBlocks);
}

fn theEngineIsToldAtTheNextSafePoint() !void {
    if (engine.capabilities.external_memory == .unsupported or engine.capabilities.heap_statistics == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    // Twice the other tests' tree: a safe point frees the trees of at most `small_tree` bytes itself, 64 KiB of them
    // waiting ([ruling parse2-55]), and this test is about one that waits for its slices.
    const ps = 1400;
    const tree = try HeldTree.makeOf(page, ps, "");
    const memory = memoryOf(page);
    const queue = queueOf(page);
    const agent = page.browser.getAgent() orelse return error.NoAgent;
    const measure = dom.tree_teardown.measureUpTo(tree.root, DeferredTeardown.high_water);
    try testing.expectEqual(HeldTree.nodesOf(ps), measure.nodes);
    try testing.expect(measure.bytes > DeferredTeardown.small_tree and measure.bytes < DeferredTeardown.dying_floor);
    // Well over a report step, so the queueing owes a report.
    try testing.expect(measure.bytes > 2 * ExternalMemory.report_step);

    // A binding exit: the engine is told the figure as it is now.
    try page.run(a_binding_exit);
    const told_alive = engine.heapStatistics(agent).external;

    dom.refcount.holderDeref(tree.held);
    try testing.expect(memory.due);
    // The next safe point - a binding's return to script - tells the
    // engine, while the tree still waits for its slices.
    try page.run(a_binding_exit);
    try testing.expect(!tree.freed());
    try testing.expectEqual(HeldTree.nodesOf(ps), queue.pendingNodes());
    const told_queued = engine.heapStatistics(agent).external;
    const fell = told_alive -| told_queued;
    if (fell + 2 * ExternalMemory.report_step < measure.bytes)
        std.debug.print("a tree of {d} B was queued: the engine's external count fell {d} B ({d} -> {d})\n", .{ measure.bytes, fell, told_alive, told_queued });
    try testing.expect(fell + 2 * ExternalMemory.report_step >= measure.bytes);

    // Its slices free it: the engine is told nothing more.
    try turnUntilFreed(page);
    try testing.expect(tree.freed());
    try page.run(a_binding_exit);
    const told_freed = engine.heapStatistics(agent).external;
    const moved = if (told_freed > told_queued) told_freed - told_queued else told_queued - told_freed;
    try testing.expect(moved <= 2 * ExternalMemory.report_step);
}

test "the engine is told a queued tree's bytes are gone at the next safe point, before its slices free them" {
    try h.onFreshThread(theEngineIsToldAtTheNextSafePoint);
}

/// `steps` on a page of a Browser that allocates from the churn tests' allocator - the queue makes and frees an item a
/// dropped tree (tests/AGENTS.md, "Tests come first") - with nothing queued and nothing dying.
fn onChurnPage(comptime name: []const u8, comptime steps: fn (page: h.Page) anyerror!void) !void {
    var churn = @import("root").poisoning.ChurnAllocator.init("dm2_dying_figure_test: " ++ name);
    {
        const browser = try h.browser_mod.Browser.init(churn.allocator(), .{ .snapshot_path = "", .enable_test_utils = true });
        defer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        const page: h.Page = .{ .browser = browser };
        // The initial about:blank's realm goes now, not in the middle of
        // what the test counts (refcount_holders_helpers.Page.open).
        for (0..3) |_| {
            try page.run("TestUtils.gc(); TestUtils.gc();");
            try turn(page);
        }
        try turnUntilFreed(page);
        try testing.expect(queueOf(page).isEmpty());
        try testing.expectEqual(@as(usize, 0), memoryOf(page).dying);
        try steps(page);
    }
    try churn.deinit();
}

/// THE DESIGN'S HOST-SIDE RED (tmp/plans/dom-memory-figure-design.md 6,
/// batch A): a script makes and drops 400,000 divs in one task, 1,250 in one
/// more, and the figure never holds a queued tree. The divs' wrappers
/// die in young collections; the agent's safe points release their references
/// and the counts queue each tree, or what is left of it (a div alone and a tree
/// of up to a thousand nodes are freed at once, GitHub #650 and #758).
/// On main the figure was the counter: with P divs queued it read P x 224 B
/// more than was alive (5.6, 14.3 and 26.8 MB at V8's three full collections
/// of this script), nothing but the queue's own bound (100,000 queued nodes)
/// freeing them in the task. Since [ruling parse2-55] the safe points free
/// them, 64 KiB of them waiting: the next test has the trees that wait.
fn theFigureHoldsNoDroppedDivInOneTask(page: h.Page) !void {
    const memory = memoryOf(page);
    const queue = queueOf(page);

    // What one detached div holds of the figure.
    try page.run("globalThis.one = document.createElement('div');");
    const per_div = dom.tree_teardown.measureUpTo(try page.node("one"), DeferredTeardown.high_water).bytes;
    try testing.expect(per_div >= runtime.SlabAllocator.slot_bytes + @sizeOf(dom.NodeBase));
    try page.collect();
    try turnUntilFreed(page);
    try testing.expect(queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), memory.dying);

    const figure_before = memory.live;
    const nodes_before = dom.instance_bridge.entryCount(page.browser.scope);
    const queued_before = queue.queued_total;
    var most_queued: usize = 0;
    var most_over: usize = 0;
    for (0..8) |_| {
        // One chunk of the task: no event loop turn before or after it.
        try page.run("for (let i = 0; i < 40; i++) { const tree = document.createElement('div'); for (let k = 0; k < 1250; k++) tree.appendChild(document.createElement('div')); }");
        const queued = queue.pendingNodes();
        most_queued = @max(most_queued, queued);
        // Divs not freed yet, less those queued: the ones whose
        // wrappers no collection has taken yet. They are alive.
        const not_freed = dom.instance_bridge.entryCount(page.browser.scope) - nodes_before;
        const alive_bytes = (not_freed - queued) * per_div;
        const figure = memory.live -| figure_before;
        most_over = @max(most_over, figure -| alive_bytes);
        // Every queued div is dying, and none of them is in the figure; nor is what waits for the next step of the releases
        // (GitHub #758).
        try testing.expectEqual(queued * per_div, memory.dying - memory.predicted);
    }
    if (most_over > 4096) std.debug.print("400,000 dropped divs in one task: the figure read up to {d} B more than was alive, with up to {d} divs queued\n", .{ most_over, most_queued });
    try testing.expect(most_over <= 4096);
    // The task did drop them: its own collections queued the trees.
    const queued_in_all = queue.queued_total - queued_before;
    if (queued_in_all < 80) std.debug.print("400,000 dropped divs in one task: its collections queued {d} trees of them\n", .{queued_in_all});
    try testing.expect(queued_in_all >= 80);
}

test "a script that drops 400,000 divs in one task: the figure never holds a queued tree" {
    try h.onFreshThread(struct {
        fn run() !void {
            try onChurnPage("400,000 dropped divs in one task", theFigureHoldsNoDroppedDivInOneTask);
        }
    }.run);
}

/// Trees that wait: a list of 4,200 nodes in an element of its own, so that it goes as one tree, larger than a safe point
/// frees (`small_tree`), replaced again and again in one task. (Its paragraphs right under the host would go one by one,
/// each a small tree.) A slice of 512 nodes runs at each return once 2 MiB are dying, so the queue grows to its bound of
/// 100,000 nodes: 14 MB of dead lists beside the one that is alive, and the figure is that one.
fn theFigureHoldsNoQueuedListInOneTask(page: h.Page) !void {
    const memory = memoryOf(page);
    const queue = queueOf(page);

    try page.run("globalThis.host = document.createElement('div'); globalThis.list = '<section>' + '<p><b>x</b></p>'.repeat(1400) + '</section>'; host.innerHTML = list;");
    try page.collect();
    try turnUntilFreed(page);
    const one = dom.tree_teardown.measureUpTo((try page.node("host")).firstChild() orelse return error.NoList, DeferredTeardown.high_water);
    try testing.expect(one.bytes > DeferredTeardown.small_tree);
    try testing.expectEqual(@as(usize, 0), memory.dying);
    const figure_of_one = memory.live;
    // What every node holds at the least.
    const least_node = @sizeOf(dom.NodeBase);

    var most_queued: usize = 0;
    var most_over: usize = 0;
    for (0..8) |_| {
        // One chunk of the task: no event loop turn before or after it.
        try page.run("for (let i = 0; i < 4; i++) host.innerHTML = list;");
        const queued = queue.pendingNodes();
        most_queued = @max(most_queued, queued);
        most_over = @max(most_over, memory.live -| figure_of_one);
        // What waits is dying, all of it.
        try testing.expect(memory.dying >= queued * least_node);
        try testing.expectEqual(memory.live + memory.dying, memory.held());
    }
    if (most_over > 4096 or most_queued < 10_000) std.debug.print("32 lists of {d} nodes ({d} B) in one task: the figure read up to {d} B more than the list that is alive, with up to {d} nodes queued\n", .{ one.nodes, one.bytes, most_over, most_queued });
    try testing.expect(most_over <= 4096);
    // The script did leave trees waiting between its chunks: the figure was tested with them.
    try testing.expect(most_queued >= 10_000);
}

test "a script that replaces a list of 4,200 nodes 32 times in one task: the figure is the list that is alive, never the ones that wait" {
    try h.onFreshThread(struct {
        fn run() !void {
            try onChurnPage("32 replaced lists in one task", theFigureHoldsNoQueuedListInOneTask);
        }
    }.run);
}

/// `n` shadow hosts in the document, each with `rows` paragraphs and their texts, and three nodes in its shadow tree, which
/// the queue does not count. A host's wrapper stays for as long as its tree is reached, since it has a shadow root to keep.
/// The shadow root is listened to, so it takes its whole destruction chain, and so does its host (dom.plain_teardown).
const make_hosts =
    \\globalThis.root = document.body.appendChild(document.createElement('section'));
    \\globalThis.fill = (n, rows) => { for (let i = 0; i < n; i++) {
    \\  const host = document.createElement('div'), shadow = host.attachShadow({ mode: 'open' });
    \\  shadow.innerHTML = '<header><slot></slot></header>';
    \\  shadow.styleSheets.length;
    \\  host.innerHTML = '<p>x</p>'.repeat(rows);
    \\  root.append(host);
    \\} };
;

/// What the collector may keep of the dead things a test counts, when it runs of its own accord: with script on the stack it
/// reads the native stack without knowing which words are pointers (cppgc's conservative scan), and an old address left there
/// keeps what it named. One host of 700 stayed so in one run of 25, for as long as the same frames came and went.
const may_stay = 8;

/// The dead trees let go of so far: queued, or freed at the safe point where the last wrapper let its reference go
/// (dom.plain_teardown Slice.freeTree).
fn letGoOf(queue: *const DeferredTeardown) usize {
    return queue.queued_total + @as(usize, @intCast(queue.books.freed_lone));
}

/// Runs script that makes no node and never lets the event loop turn until the collector, of its own accord, has let go of
/// `trees` dead trees more than `from`, but for the few that may stay. (TestUtils.gc() would not do: a collection that script
/// asks for frees all it finds, there and then.) Answers the most nodes, of trees of `nodes_a_tree`, that a run of it found
/// waiting and left so. Not those of its own trees: a return frees what is past the queue's bound and then tells the
/// collector the figure, which may let go of more, and those the next return finds.
fn untilLetGo(page: h.Page, from: usize, trees: usize, nodes_a_tree: usize) !usize {
    const queue = queueOf(page);
    var most: usize = 0;
    for (0..4000) |_| {
        const all = letGoOf(queue) - from + may_stay >= trees and !queue.finalizersWaiting();
        const queued = queue.queued_total;
        try page.run(if (all) a_binding_exit else "globalThis.last = new ArrayBuffer(8 << 20); " ++ a_binding_exit);
        most = @max(most, queue.pendingNodes() -| nodes_a_tree * (queue.queued_total - queued));
        if (all) return most;
    }
    return error.NothingLetGo;
}

fn aCostlyTreeWaits(page: h.Page) !void {
    const queue = queueOf(page);
    const hosts = 700;
    // Rows the parser made, that no script ever had: a return frees them, but for the last 64 KiB.
    try page.run(std.fmt.comptimePrint("globalThis.box = document.body.appendChild(document.createElement('div')); box.innerHTML = '<p>x</p>'.repeat({d});", .{4 * hosts}));
    try page.run("box.textContent = '';");
    for (0..4) |_| try page.run(a_binding_exit);
    try testing.expect(queue.small_waiting <= DeferredTeardown.small_floor);
    try testing.expect(queue.pendingNodes() < hosts);
    try turnUntilFreed(page);

    // Shadow hosts, whose own frees each take ten times the work: none goes at a return.
    try page.run(make_hosts);
    try page.run(std.fmt.comptimePrint("fill({d}, 1);", .{hosts}));
    try page.collect();
    try turnUntilFreed(page);
    const nodes_before = dom.instance_bridge.entryCount(page.browser.scope);
    const queued_before = queue.queued_total;
    const let_go_before = letGoOf(queue);
    try page.run("root.textContent = '';");
    _ = try untilLetGo(page, let_go_before, hosts, 3);
    for (0..8) |_| try page.run(a_binding_exit);
    // A host, its paragraph and the text in it.
    const went = queue.queued_total - queued_before;
    const counted = 3 * went;
    if (queue.pendingNodes() < counted) std.debug.print("{d} of the {d} nodes of dead shadow hosts wait\n", .{ queue.pendingNodes(), counted });
    try testing.expect(queue.pendingNodes() >= counted);
    try testing.expect(queue.small_waiting <= DeferredTeardown.small_floor);

    // The event loop frees them, all of them, with the three nodes of each host's shadow tree.
    try turnUntilFreed(page);
    try testing.expect(dom.instance_bridge.entryCount(page.browser.scope) + 6 * went <= nodes_before);
}

test "small dead trees whose nodes take their whole destruction chains wait for the event loop, and plain ones go at a return" {
    try h.onFreshThread(struct {
        fn exercise() !void {
            try onChurnPage("shadow hosts that wait", aCostlyTreeWaits);
        }
    }.exercise);
}

/// Rows whose style a script read once. The collector let go of each one's wrapper and of its style object, and a row has the
/// place of that object left (dom.node_rare_data.isSpent), which is nothing to end.
fn aRowWhoseStyleWasReadGoesAtAReturn(page: h.Page) !void {
    const queue = queueOf(page);
    const rows = 2800;
    try page.run(std.fmt.comptimePrint("globalThis.box = document.body.appendChild(document.createElement('div')); box.innerHTML = '<p>x</p>'.repeat({d}); (() => {{ for (const row of box.children) row.style; }})();", .{rows}));
    try page.collect();
    try turnUntilFreed(page);
    const let_go_before = letGoOf(queue);
    try page.run("box.textContent = '';");
    _ = try untilLetGo(page, let_go_before, rows, 2);
    for (0..8) |_| try page.run(a_binding_exit);
    if (queue.pendingNodes() >= rows / 4) std.debug.print("{d} nodes of {d} dead rows wait for the event loop\n", .{ queue.pendingNodes(), rows });
    try testing.expect(queue.pendingNodes() < rows / 4);
    try testing.expect(queue.small_waiting <= DeferredTeardown.small_floor);
}

test "dead rows whose style a script read once go at a return to script, as rows that no script had do" {
    try h.onFreshThread(struct {
        fn exercise() !void {
            try onChurnPage("rows whose style was read", aRowWhoseStyleWasReadGoesAtAReturn);
        }
    }.exercise);
}

/// 3,000 shadow hosts of 41 nodes that the queue counts, more than its bound, die in one task that never lets the event loop
/// turn.
fn costlyTreesAreBounded(page: h.Page) !void {
    const queue = queueOf(page);
    const hosts = 3000;
    try page.run(make_hosts);
    try page.run(std.fmt.comptimePrint("fill({d}, 20);", .{hosts}));
    const let_go_before = letGoOf(queue);
    try page.run("root.textContent = '';");
    const most = try untilLetGo(page, let_go_before, hosts, 41);
    // The bound every tree has: what waits past it is freed at the return that finds it so.
    if (most > DeferredTeardown.high_water or most < DeferredTeardown.high_water / 4) std.debug.print("at most {d} nodes of dead shadow hosts waited in one task\n", .{most});
    try testing.expect(most <= DeferredTeardown.high_water);
    try testing.expect(most >= DeferredTeardown.high_water / 4);
}

test "dead shadow hosts of a script that never lets the event loop turn wait up to the queue's own bound, and no further" {
    try h.onFreshThread(struct {
        fn exercise() !void {
            try onChurnPage("shadow hosts dropped in one task", costlyTreesAreBounded);
        }
    }.exercise);
}
