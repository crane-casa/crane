//! GitHub #650: what a full collection asks for each live node wrapper.
//!
//! The collector reaches a node's wrapper, its anchor is traced, and the walk
//! asks whether it has been over the node's tree and over its document's tree
//! in this collection (engine.traceVisitOnce). Nearly always it has: the
//! elements a page keeps are a few trees of a few documents. The adapter
//! remembered the one tree it was asked about last, and the walk asks about
//! two in turn, so every wrapper of a detached tree paid two hash look-ups -
//! 494 of the 735 instructions its trace took, where Blink's marking of a
//! node takes 598 in all.
//!
//! Counted here: the look-ups of one collection are as many as the trees,
//! not as many as the wrappers. And what the walk keeps is what it kept.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const engine = @import("engine");
const interfaces = @import("interfaces");

const DeferredTeardown = runtime.gc.DeferredTeardown;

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

const looked_up = "node_wrapper_walk_lookups";

/// `setup` keeps `wrappers` node wrappers; what the full collections of one
/// request look up.
fn lookupsOfACollection(setup: []const u8, wrappers: i64) !i64 {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    try page.run(setup);
    page.fullGC();
    const walks = try counter(page, "node_wrapper_walks");
    const before = try counter(page, looked_up);
    const fulls = try counter(page, "full_gc_count");
    page.fullGC();
    const collections = try counter(page, "full_gc_count") - fulls;
    const lookups = try counter(page, looked_up) - before;
    std.debug.print("node650 fact: {d} collections walked from {d} anchors and looked {d} trees up\n", .{ collections, try counter(page, "node_wrapper_walks") - walks, lookups });
    // The case is what it says: each wrapper was reached.
    try testing.expect(try counter(page, "node_wrapper_walks") - walks >= wrappers * collections);
    return @divTrunc(lookups, collections);
}

test "node650: the wrappers of one detached tree look its two trees up once, not once each" {
    const lookups = try lookupsOfACollection("globalThis.root = new Document().createElement('div'); globalThis.kept = [];" ++
        "for (let i = 0; i < 5000; i++) kept.push(root.appendChild(root.ownerDocument.createElement('p')));", 5000);
    try testing.expect(lookups < 50);
}

test "node650: wrappers of detached elements that are trees of their own look their document's tree up once" {
    const lookups = try lookupsOfACollection("globalThis.d = new Document(); globalThis.kept = [];" ++
        "for (let i = 0; i < 5000; i++) kept.push(d.createElement('p'));", 5000);
    try testing.expect(lookups < 50);
}

test "node650: wrappers in a document's own tree look it up once" {
    const lookups = try lookupsOfACollection("globalThis.d = new Document(); globalThis.root = d.appendChild(d.createElement('div')); globalThis.kept = [];" ++
        "for (let i = 0; i < 5000; i++) kept.push(root.appendChild(d.createElement('p')));", 5000);
    try testing.expect(lookups < 50);
}

test "node650: what a wrapper keeps is kept, whichever trees the walk was asked about before it" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    const page = try Page.open(&queue);
    defer page.close();
    // Eight documents of three kinds: script keeps an element of each - alone,
    // in a detached tree, or in the document - and no document, whose wrapper
    // has a property of the page's own; the elements in every order.
    try page.run("globalThis.kept = []; for (let i = 0; i < 8; i++) {" ++
        "  const d = new Document(); d.mark = 'd' + i;" ++
        "  const alone = d.createElement('a'), tree = d.createElement('div'), inner = tree.appendChild(d.createElement('b'));" ++
        "  tree.mark = 't' + i;" ++
        "  const root = d.appendChild(d.createElement('r')); root.mark = 'r' + i;" ++
        "  kept.push([alone, inner, i % 2 ? root.appendChild(d.createElement('i')) : d.createComment('')]);" ++
        "}" ++
        "globalThis.order = [0, 1, 2].flatMap((j) => kept.map((k) => k[(j + kept.indexOf(k)) % 3])); 0");
    const whole = "kept.every((k, i) => k.every((n) => n.ownerDocument.mark === 'd' + i) && k[1].parentNode.mark === 't' + i && k[0].ownerDocument.documentElement.mark === 'r' + i)";
    for (0..3) |_| {
        page.fullGC();
        try page.expectHolds(whole);
    }
    // Two of the three let go, and only the last kept.
    try page.run("globalThis.kept = kept.map((k) => k[0]); globalThis.order = null;");
    page.fullGC();
    try page.expectHolds("kept.every((n, i) => n.ownerDocument.mark === 'd' + i && n.ownerDocument.documentElement.mark === 'r' + i)");
}
