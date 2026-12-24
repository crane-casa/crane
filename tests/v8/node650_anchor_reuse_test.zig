//! GitHub #650: the anchor of a wrapper V8 dropped in a young collection is
//! the next wrap's, in place.
//!
//! A wrapper points at an anchor on the agent's C++ heap (v8_wrapper.cpp
//! NodeAnchor, PlatformAnchor, HolderAnchor). When a young collection drops
//! the wrapper, the anchor is garbage; until this change each was taken out of
//! its registry, listed, and freed one by one at the agent's next safe point,
//! and the next wrap made a new one: about 440 instructions of every wrapper
//! that dies young, of 4,650 for the whole of its life (Chrome: 860).
//!
//! Now a dropped anchor waits on a list threaded through its own fields, and
//! the next wrap of its kind takes it. What this file pins:
//! - a loop that makes and drops wrappers makes no more anchors than it has
//!   wrappers at once, for a node, for an object whose wrapper is held by a
//!   weak handle (an Event) and for a holder of nodes (a NodeList);
//! - a full collection takes what no wrap took, from the list too;
//! - an anchor taken again answers for its new object only;
//! - V8 marking incrementally: an anchor taken while it marks - one that
//!   waited since before, or one dropped meanwhile - lives through the
//!   collection's end, with its new object, and what still waits then goes.
//!
//! An object that is no node has no anchor while it is young, and most never get
//! one (young_objects.zig): the page here gives each its anchor from the start.

const std = @import("std");
const test_process = @import("test_process.zig");
const settled_from_the_start = @import("settled_from_the_start.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");

const DeferredTeardown = runtime.gc.DeferredTeardown;
const SlabAllocator = runtime.SlabAllocator;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) engine.Reporter {
        return .{ .report = report, .host = self };
    }
};

const Page = struct {
    agent: *engine.Agent,
    realm: runtime.Context,
    queue: *DeferredTeardown,

    fn open(queue: *DeferredTeardown) !Page {
        test_process.start();
        const agent = try engine.createAgent(.{
            .can_block = false,
            .from_snapshot = false,
            .hooks = &test_process.no_hooks,
            .host = null,
            .deferred_teardown = queue,
            .allocator = std.heap.c_allocator,
        });
        errdefer engine.destroyAgent(agent);
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        settled_from_the_start.from(realm);
        return .{ .agent = agent, .realm = realm, .queue = queue };
    }

    fn close(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn run(self: Page, source: []const u8) !void {
        var reports: Reports = .{};
        const held = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
    }

    fn holds(self: Page, source: []const u8) !bool {
        var reports: Reports = .{};
        const held = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        defer held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
        return engine.toBoolean(self.realm, held.value);
    }

    fn expectHolds(self: Page, source: []const u8) !void {
        if (!try self.holds(source)) {
            std.debug.print("does not hold: {s}\n", .{source});
            return error.TestExpectedTrue;
        }
    }

    fn instance(self: Page, source: []const u8) !*runtime.Instance {
        var reports: Reports = .{};
        const held = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        defer held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
        return engine.convertToPlatformObject(self.realm, held.value) orelse error.NotAPlatformObject;
    }

    fn enter(self: Page) bool {
        const entered = ffi.v8_Isolate_GetCurrent() != self.isolate();
        if (entered) ffi.v8_Isolate_Enter(self.isolate());
        return entered;
    }

    fn leave(self: Page, entered: bool) void {
        if (entered) ffi.v8_Isolate_Exit(self.isolate());
    }

    /// Requested full collections, twice, their releases drained and the
    /// garbage trees freed.
    fn fullGC(self: Page) void {
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        ffi.v8_Isolate_RequestGarbageCollection(self.isolate());
        self.queue.drainAll();
    }

    /// At least `n` scavenges, nothing run after them: the drain they owe
    /// waits for the agent's next safe point (`pump`'s).
    fn scavenge(self: Page, n: u32) !void {
        const entered = self.enter();
        defer self.leave(entered);
        const before = ffi.v8_Debug_MinorGCCount(self.isolate());
        ffi.v8_test_Isolate_MinorGC(self.isolate(), n);
        try testing.expect(ffi.v8_Debug_MinorGCCount(self.isolate()) >= before + n);
    }

    /// At least `n` scavenges, then the agent's pump - its posted tasks and
    /// its safe point, where the drain a scavenge owes runs - and its queue.
    fn minorGC(self: Page, n: u32) !void {
        try self.scavenge(n);
        self.pump();
        self.queue.drainAll();
    }

    /// Run the agent's posted platform tasks until none is left.
    fn pump(self: Page) void {
        const entered = self.enter();
        defer self.leave(entered);
        while (ffi.v8_Platform_PumpMessageLoop(self.isolate())) {}
    }

    /// Node wrappers V8 dropped in this agent's scavenges so far.
    fn dropped(self: Page) u64 {
        return ffi.v8_test_NodeWrappers_Dropped(self.isolate());
    }

    fn probe(self: Page, node: *dom.NodeBase) ffi.NodeWrapperProbe {
        const entered = self.enter();
        defer self.leave(entered);
        var seen: ffi.NodeWrapperProbe = undefined;
        ffi.v8_test_NodeWrapper_Probe(self.isolate(), @ptrCast(runtime.lifetime.slotOf(node)), &seen);
        return seen;
    }
};

/// The adapter's counter `name` with the page's isolate entered (the
/// anchors' and the C++ heap's figures are the current isolate's).
fn counter(page: Page, name: []const u8) !i64 {
    const entered = page.enter();
    defer page.leave(entered);
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// The bytes alive on the page's C++ heap, object by object.
fn liveBytes(page: Page) i64 {
    const entered = page.enter();
    defer page.leave(entered);
    return @intCast(ffi.v8_test_CppHeap_LiveBytes(page.isolate()));
}

const reused_name = "node_anchors_reused";
const made_name = "node_anchors_made";
const waiting_name = "node_anchors_dropped_waiting";

/// Five times: `churn` run, which makes `at_once` wrappers and drops them,
/// then young collections. A wrapper takes an anchor that waits, or makes one.
fn expectOneRoundsAnchors(setup: []const u8, churn: []const u8, at_once: i64) !void {
    const rounds = 5;
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run(setup);
    page.fullGC();
    const fulls_before = try counter(page, "full_gc_count");
    const reused_before = try counter(page, reused_name);
    const made_before = try counter(page, made_name);
    for (0..rounds) |_| {
        try page.run(churn);
        try page.minorGC(4);
    }
    // A full collection takes what waits: the round after it makes its own
    // anchors, as the first one does. V8 chooses one or two here, for what it
    // is told the dropped objects hold.
    const fulls = try counter(page, "full_gc_count") - fulls_before;
    const made = try counter(page, made_name) - made_before;
    const reused = try counter(page, reused_name) - reused_before;
    std.debug.print("node650 fact: {d} wrappers in {d} rounds, {d} full collection(s): {d} anchors made, {d} taken again\n", .{ rounds * at_once, rounds, fulls, made, reused });
    try testing.expect(fulls <= 2);
    // No more anchors than wrappers there can be at once: a round's.
    try testing.expect(made <= (1 + fulls) * at_once + 100);
    try testing.expect(reused >= (rounds - 1 - fulls) * at_once - 100);
}

test "node650: a loop that makes and drops nodes makes one round's anchors, not every round's" {
    try expectOneRoundsAnchors("globalThis.d = new Document();", "for (let i = 0; i < 10000; i++) d.createElement('div');", 10_000);
}

test "node650: a loop that makes and drops Events, whose wrappers a weak handle holds, makes one round's anchors" {
    try expectOneRoundsAnchors("", "for (let i = 0; i < 10000; i++) new Event('x');", 10_000);
}

test "node650: a loop that makes and drops holders of nodes, static NodeLists, makes one round's anchors" {
    try expectOneRoundsAnchors("globalThis.root = new Document().createElement('div');", "for (let i = 0; i < 5000; i++) root.querySelectorAll('b');", 5_000);
}

test "node650: a full collection takes the anchors no wrap took" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("globalThis.d = new Document(); globalThis.root = d.createElement('div');");
    page.fullGC();
    const live_before = liveBytes(page);
    const registered_before = try counter(page, "node_anchors_registered");

    try page.run("for (let i = 0; i < 10000; i++) { d.createElement('div'); new Event('x'); }");
    try page.minorGC(4);
    const fulls = try counter(page, "full_gc_count");
    const waiting = try counter(page, waiting_name);
    std.debug.print("node650 fact: {d} anchors wait for a wrap\n", .{waiting});
    try testing.expect(waiting >= 15_000);
    // None of them is counted among those whose wrapper may live.
    try testing.expect(try counter(page, "node_anchors_registered") - registered_before < 100);

    page.fullGC();
    try testing.expect(try counter(page, "full_gc_count") > fulls);
    try testing.expectEqual(@as(i64, 0), try counter(page, waiting_name));
    try testing.expect(liveBytes(page) - live_before < 4096);
}

test "node650: an anchor taken again answers for its new node, and the node it had is wrapped by another" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // Two trees of 2,000 elements; the first one's wrapped and dropped.
    try page.run("globalThis.d = new Document();" ++
        "globalThis.tree = (name) => { const r = d.createElement('div'); for (let i = 0; i < 2000; i++) r.appendChild(d.createElement(name)).setAttribute('n', name + i); return r; };" ++
        "globalThis.one = tree('p'); globalThis.two = tree('b');");
    try page.minorGC(4);
    const first = try page.instance("one.firstChild");
    const node = dom.instance_bridge.getNodeBase(first) orelse return error.NotANode;
    const slot = runtime.lifetime.slotOf(node);
    const anchor = page.probe(node).anchor;
    try testing.expect(anchor != null);
    try page.run("{ let k = 0; for (let e = one.firstChild; e; e = e.nextSibling) k++; if (k !== 2000) throw new Error('' + k); }");
    try page.minorGC(4);
    try testing.expect(slot.isEmpty());

    // The second one's, kept: every anchor is one the first had.
    const made = try counter(page, made_name);
    const reused = try counter(page, reused_name);
    try page.run("globalThis.kept = []; for (let e = two.firstChild; e; e = e.nextSibling) kept.push(e);");
    try testing.expectEqual(made, try counter(page, made_name));
    try testing.expect(try counter(page, reused_name) - reused >= 2000);
    try testing.expect(slot.isEmpty());
    try page.expectHolds("kept.length === 2000 && kept.every((e, i) => e.getAttribute('n') === 'b' + i && e.localName === 'b' && e.parentNode === two)");

    // And the first one's nodes, wrapped again beside them.
    try page.expectHolds("(() => { let i = 0; for (let e = one.firstChild; e; e = e.nextSibling, i++) if (e.getAttribute('n') !== 'p' + i || kept.includes(e)) return false; return i === 2000; })()");
    try page.run("globalThis.held = one.firstChild;");
    const again = page.probe(node);
    try testing.expectEqual(@as(?*anyopaque, @ptrCast(slot)), again.anchor_slot);
    page.fullGC();
    try page.expectHolds("held === one.firstChild && held.getAttribute('n') === 'p0'");
    try page.expectHolds("kept.every((e, i) => e.getAttribute('n') === 'b' + i && e.parentNode === two)");
}

/// One full collection V8 marks for incrementally, with wrappers dropped and
/// made while it marks. False when it ended before the case was over: nothing
/// is shown then. V8 ends a marking by itself about 50 ms after it has marked
/// all there is, in a posted task, or in place of any young collection asked
/// for meanwhile: so little runs while it marks, no pump and no collection.
fn reuseWhileMarking() !bool {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run("globalThis.d = new Document(); globalThis.root = d.createElement('div');" ++
        "globalThis.tree = (name) => { const r = d.createElement('div'); for (let i = 0; i < 100; i++) r.appendChild(d.createElement(name)).setAttribute('n', name + i); return r; };" ++
        "globalThis.one = tree('p'); globalThis.two = tree('b');" ++
        // Live ballast: V8's marking has work left while the case runs.
        "globalThis.ballast = Array.from({ length: 400000 }, (_, i) => ({ i }));");
    page.fullGC();
    try page.run("for (let i = 0; i < 1000; i++) { d.createElement('div'); new Event('x'); }");
    try page.minorGC(4);
    // Wrappers nothing holds when the marking begins, dropped while it runs.
    try page.run("{ let k = 0; for (let e = one.firstChild; e; e = e.nextSibling) k++; if (k !== 100) throw new Error('' + k); }");
    const first = dom.instance_bridge.getNodeBase(try page.instance("one.firstChild")) orelse return error.NotANode;
    const waiting = try counter(page, waiting_name);
    try testing.expect(waiting >= 1500);
    var waited: i64 = 0;
    var dropped: i64 = 0;
    var dropped_meanwhile: i64 = 0;
    {
        const entered = page.enter();
        defer page.leave(entered);
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(page.isolate()));
        // Nodes made while V8 marks take anchors that waited since before it
        // did: none of those is marked, and nothing reaches one but its new
        // wrapper.
        const before_nodes = try counter(page, reused_name);
        try page.run("globalThis.nodes = Array.from({ length: 100 }, (_, i) => { const e = root.appendChild(d.createElement('i')); e.id = 'n' + i; return e; });");
        waited = try counter(page, reused_name) - before_nodes;
        // The first tree's wrappers dropped, and their anchors - the newest
        // that wait - the second one's.
        var node: ?*dom.NodeBase = first;
        while (node) |at| : (node = at.next_sibling) {
            if (ffi.v8_test_NodeWrapper_DropAsYoung(page.isolate(), @ptrCast(runtime.lifetime.slotOf(at)))) dropped += 1;
        }
        const before_two = try counter(page, reused_name);
        try page.run("globalThis.kept = []; for (let e = two.firstChild; e; e = e.nextSibling) kept.push(e);");
        dropped_meanwhile = try counter(page, reused_name) - before_two;
        const still = ffi.v8_test_Isolate_CppHeapIsMarking(page.isolate());
        std.debug.print("node650 fact: {d} waited, {d} dropped while V8 marked ({s} at the end); {d} wraps took one that waited before, {d} one dropped meanwhile\n", .{ waiting, dropped, if (still) "marking" else "not marking", waited, dropped_meanwhile });
        if (!still) return false;
    }
    try testing.expect(waited >= 100);
    try testing.expect(dropped >= 90);
    try testing.expect(dropped_meanwhile >= 100);

    // The collection ends, and one more: every object made meanwhile is
    // whole, and answers for itself. What still waited is the collection's.
    for (0..2) |_| {
        page.fullGC();
        try testing.expectEqual(@as(i64, 0), try counter(page, waiting_name));
        try page.expectHolds("nodes.length === 100 && nodes.every((e, i) => e.id === 'n' + i && e === root.childNodes[i])");
        try page.expectHolds("kept.length === 100 && kept.every((e, i) => e.getAttribute('n') === 'b' + i && e.parentNode === two)");
        try page.expectHolds("(() => { let i = 0; for (let e = one.firstChild; e; e = e.nextSibling, i++) if (e.getAttribute('n') !== 'p' + i || kept.includes(e)) return false; return i === 100; })()");
        // The anchors of this round's garbage are taken by the next wraps.
        try page.run("for (let i = 0; i < 1000; i++) { d.createElement('i'); new Event('z'); }");
        try page.minorGC(4);
    }
    try page.expectHolds("nodes.every((e, i) => e.id === 'n' + i) && kept.every((e, i) => e.getAttribute('n') === 'b' + i)");
    return true;
}

test "node650: V8 marking: what waited is the collection's, and an anchor dropped and taken again meanwhile lives through it" {
    for (0..4) |_| if (try reuseWhileMarking()) return;
    std.debug.print("the collection ended before the case did, four times\n", .{});
    return error.Inconclusive;
}

/// What the first full collection's end saw of two anchors nothing but their
/// own dead wrappers ever named.
const AtFirstEnd = struct {
    wrapped_before: *ffi.PlatformAnchorWatch,
    wrapped_meanwhile: *ffi.PlatformAnchorWatch,
    collections: u32 = 0,
    before: c_int = 7,
    meanwhile: c_int = 7,

    fn seen(data: ?*anyopaque) callconv(.c) void {
        const self: *AtFirstEnd = @ptrCast(@alignCast(data.?));
        self.collections += 1;
        if (self.collections != 1) return;
        self.before = ffi.v8_test_PlatformAnchorWatch_Names(self.wrapped_before);
        self.meanwhile = ffi.v8_test_PlatformAnchorWatch_Names(self.wrapped_meanwhile);
    }
};

const Bare = struct {
    var instance: runtime.Instance = undefined;
    const methods: u8 = 0;
    const vtable: runtime.VTable = .{ .name = "Bare", .deinit = null, .methods_ptr = &methods };

    /// An object made as a wrapper is, bound to the instance, that nothing
    /// keeps from here on; a watch on its anchor.
    fn bound(page: Page) !*ffi.PlatformAnchorWatch {
        const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx orelse return error.NoContext));
        const object = test_process.nodeWrapperObject(page.isolate(), context) orelse return error.InstanceFailed;
        defer ffi.v8_Object_Dispose(object);
        try testing.expect(ffi.v8_PlatformObject_Bind(page.isolate(), object, &instance, false));
        return ffi.v8_test_PlatformAnchorWatch_New(page.isolate(), object) orelse error.NoAnchor;
    }
};

/// False when the collection ended before the case was over.
fn barrierMarksATakenAnchor() !bool {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    Bare.instance = .{ .vtable = &Bare.vtable, .state = undefined, .ctx = page.realm };
    try page.run("globalThis.ballast = Array.from({ length: 400000 }, (_, i) => ({ i }));");
    page.fullGC();
    const entered = page.enter();
    defer page.leave(entered);

    // The control: wrapped with no collection marking, then dead.
    const control = try Bare.bound(page);
    defer ffi.v8_test_PlatformAnchorWatch_Delete(control);
    // Dropped before the marking begins: their anchors wait, none is marked.
    // Points, whose anchors are of the kind `bound` takes: an Event's names
    // the nodes its event holds (HolderAnchor).
    try page.run("for (let i = 0; i < 100; i++) new DOMPoint();");
    try page.scavenge(1);
    try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(page.isolate()));
    const reused = try counter(page, reused_name);
    const taken = try Bare.bound(page);
    defer ffi.v8_test_PlatformAnchorWatch_Delete(taken);
    if (!ffi.v8_test_Isolate_CppHeapIsMarking(page.isolate())) return false;
    try testing.expectEqual(@as(i64, 1), try counter(page, reused_name) - reused);

    var at_end: AtFirstEnd = .{ .wrapped_before = control, .wrapped_meanwhile = taken };
    const probe = ffi.v8_test_FullGCEpilogueProbe_New(page.isolate(), &AtFirstEnd.seen, &at_end);
    defer ffi.v8_test_FullGCEpilogueProbe_Delete(probe);
    // Requested, so with no scan of the native stack: the first of them ends
    // the marking under way, the next begins afresh.
    ffi.v8_test_Isolate_CollectWithoutDrain(page.isolate());
    ffi.v8_test_Isolate_CollectWithoutDrain(page.isolate());
    std.debug.print("node650 fact: at the end of the collection that was marking, the control's anchor names {d}, the taken one's {d}\n", .{ at_end.before, at_end.meanwhile });
    try testing.expect(at_end.collections >= 2);
    // Nothing reached either wrapper: the control's anchor went, and the
    // other's is there because its wrap marked it.
    try testing.expectEqual(@as(c_int, -1), at_end.before);
    try testing.expectEqual(@as(c_int, 1), at_end.meanwhile);
    try testing.expectEqual(@as(c_int, -1), ffi.v8_test_PlatformAnchorWatch_Names(taken));
    return true;
}

test "node650: a wrap that takes an anchor while V8 marks runs V8's write barrier: the anchor is marked though nothing reaches its wrapper" {
    // V8 marks a wrapped pointer's object at the wrap whenever a full
    // collection is marking, the wrapper reached or not (15.7.112.43
    // src/heap/heap-write-barrier.cc:469-494 WriteBarrier::ForCppHeapPointer).
    // A wrapper the marker had already visited keeps its anchor by that alone.
    for (0..4) |_| if (try barrierMarksATakenAnchor()) return;
    std.debug.print("the collection ended before the case did, four times\n", .{});
    return error.Inconclusive;
}
