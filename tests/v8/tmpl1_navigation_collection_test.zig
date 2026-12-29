//! The collection after a main frame's navigation (navigation_collection.zig)
//! counts the DOM memory the agent reports (engine.AgentOptions.
//! external_memory) in "the page being left used much memory" - beside V8's
//! heap and its ArrayBuffer backing stores (v8::HeapStatistics
//! used_heap_size + external_memory), which do not show it. Blink's
//! threshold is the renderer's whole footprint (OomInterventionImpl::Check
//! reads the process's private footprint, Chromium 157.0.8103.50
//! third_party/blink/renderer/controller/oom_intervention_impl.cc) - its DOM
//! is on V8's C++ heap. Without the DOM, a page heavy in DOM and light in
//! script could be left uncollected while the same page with a bigger heap
//! was collected: lane tmpl1's realms hold less heap, and four chain figures
//! of the cost window of 2026-11-20 read 10 to 32% higher at the chain's end
//! (load.docs, load.app, memory.page-growth).
//!
//! Each test makes its own agent and its own figure, moved by hand: what the
//! adapter reads is the figure, whoever moves it (dom.instance_bridge does,
//! in a Browser).

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const protocol = @import("engine");
const interfaces = @import("interfaces");

const DeferredTeardown = runtime.gc.DeferredTeardown;
const ExternalMemory = runtime.gc.ExternalMemory;
const megabyte: usize = 1024 * 1024;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

/// A tab: an agent that reports `memory`, and its top-level realm, which
/// `navigate` replaces as a navigation's commit does.
const Tab = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open(queue: *DeferredTeardown, memory: *ExternalMemory) !Tab {
        test_process.start();
        const no_hooks: protocol.HostHooks = .{};
        const agent = try protocol.createAgent(.{
            .can_block = false,
            .from_snapshot = false,
            .hooks = &no_hooks,
            .host = null,
            .deferred_teardown = queue,
            .external_memory = memory,
            .allocator = std.heap.c_allocator,
        });
        errdefer protocol.destroyAgent(agent);
        return .{ .agent = agent, .realm = try windowRealm(agent, .new_window_proxy) };
    }

    fn close(self: *Tab) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn windowRealm(agent: *protocol.Agent, global_this: protocol.GlobalThis) !runtime.Context {
        return protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://tmpl1.test",
            .global_this = global_this,
            .create_global_object = WindowHost.createGlobalObject,
        });
    }

    fn isolate(self: Tab) *v8.ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    /// A new Window behind the realm's WindowProxy, and the old document's
    /// realm goes: what a navigation's commit does.
    fn navigate(self: *Tab) !void {
        const next = try windowRealm(self.agent, .{ .window_proxy_of = self.realm });
        protocol.destroyWindowRealm(self.realm, .global_detached);
        self.realm = next;
    }

    /// The tab goes to another page, and the back/forward cache keeps this one: its realm.
    fn keep(self: *Tab) !runtime.Context {
        const kept = self.realm;
        self.realm = try windowRealm(self.agent, .new_window_proxy);
        return kept;
    }

    fn letGo(self: Tab) *v8.navigation_collection.LetGo {
        return &v8.isolate_templates.getTemplateStorage(self.isolate()).?.let_go;
    }

    /// A script that calls a binding and returns into script: the outermost
    /// binding exit, where the agent reports its figure. A member with a DOM
    /// algorithm: nodeType and the other direct members end none.
    fn callBinding(self: Tab) !void {
        var reports: Reports = .{};
        const held = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = "(globalThis.doc ??= new Document()).normalize();" }, "", null, reports.reporter());
        held.release();
        try testing.expectEqual(@as(usize, 0), reports.count);
    }

    /// V8's heap as HeapStatistics shows it: its objects plus its
    /// ArrayBuffer backing stores - not the DOM the agent reports.
    fn heapHeld(self: Tab) usize {
        var used: usize = 0;
        var external: usize = 0;
        v8.ffi.v8_Isolate_GetHeapUsage(self.isolate(), &used, null, &external);
        return used + external;
    }

    fn collectionsSent(self: Tab) u64 {
        return v8.protocol_agents.navigationCollectionsOf(self.isolate());
    }

    /// What the agent's collections were worth, and when it may ask for the next young one.
    fn pace(self: Tab) *v8.young_rounds.Pace {
        return &v8.isolate_templates.getTemplateStorage(self.isolate()).?.young_pace;
    }

    fn fullCollections(self: Tab) u64 {
        var count: u64 = 0;
        var most: u64 = 0;
        var usual: u64 = 0;
        v8.ffi.v8_Debug_FullGCPauses(self.isolate(), &count, &most, &usual);
        return count;
    }
};

test "a navigation that leaves much DOM behind and little heap is collected: the measure counts the DOM the agent reports" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();

    // A page heavy in DOM: 32 MB of it, reported at the next binding exit.
    memory.add(32 * megabyte);
    defer memory.sub(32 * megabyte);
    try tab.callBinding();
    try testing.expectEqual(memory.live, v8.external_memory.reportedOn(tab.isolate()));
    // A threshold the heap alone does not reach, and the heap with the DOM
    // does.
    const threshold = tab.heapHeld() + 8 * megabyte;
    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), threshold);
    const sent_before = tab.collectionsSent();

    try tab.navigate();
    try testing.expect(tab.heapHeld() < threshold);
    _ = protocol.runEngineTasks(tab.agent);
    try testing.expectEqual(sent_before + 1, tab.collectionsSent());
}

test "a navigation that leaves little DOM and little heap behind is not collected" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();

    // 1 MB of DOM, reported: the heap and it stay under the threshold.
    memory.add(1 * megabyte);
    defer memory.sub(1 * megabyte);
    try tab.callBinding();
    try testing.expectEqual(memory.live, v8.external_memory.reportedOn(tab.isolate()));
    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), tab.heapHeld() + 8 * megabyte);
    const sent_before = tab.collectionsSent();

    try tab.navigate();
    _ = protocol.runEngineTasks(tab.agent);
    try testing.expectEqual(sent_before, tab.collectionsSent());
}

/// A page's nodes, `bytes` each, on the agent's queue as those of a page that was left are (DeferredTeardown.left).
const Left = struct {
    memory: *ExternalMemory,
    nodes: usize,
    instance: runtime.Instance = undefined,

    const bytes = 256;

    fn run(item: *DeferredTeardown.Item, budget: usize) DeferredTeardown.Progress {
        const self: *Left = @ptrCast(@alignCast(item.data.?));
        const n = @min(budget, self.nodes);
        self.nodes -= n;
        self.memory.sub(n * bytes);
        return .{ .freed = n, .done = self.nodes == 0 };
    }

    fn queue(self: *Left, q: *DeferredTeardown) !void {
        const steps: *const DeferredTeardown.Steps = &.{ .run = run, .at_return = false, .left = true };
        try testing.expect(q.push(.{ .instance = &self.instance, .generation = 1, .owner = null, .steps = steps, .data = self, .dying = .{ .memory = self.memory, .bytes = 0 } }));
    }
};

test "bst598: the collection that a navigation owes says nothing of what the page that is there now keeps" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();
    // The nodes of a page that the tab leaves, which have been there for a while.
    memory.add(32 * megabyte);
    defer memory.sub(memory.live);
    v8.ffi.v8_Isolate_RequestGarbageCollection(tab.isolate());
    try tab.callBinding();
    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), megabyte);
    const sent_before = tab.collectionsSent();

    // The next page has made much in its tasks, less than brings a young collection, and drops nothing of it.
    try tab.navigate();
    memory.add(2 * v8.young_rounds.least_told);
    v8.young_rounds.betweenTasks(tab.isolate());
    try testing.expect(tab.pace().before_task >= 2 * v8.young_rounds.least_told);
    // The collection comes, and takes nothing of the nodes: those of the page that was left go behind it.
    _ = protocol.runEngineTasks(tab.agent);
    try testing.expectEqual(sent_before + 1, tab.collectionsSent());
    _ = protocol.runEngineTasks(tab.agent);
    try testing.expect(tab.pace().mayAsk());
    try testing.expectEqual(v8.young_rounds.most_grown, tab.pace().due());
}

test "bst598: what a full collection found dead is counted once a page that was left, and that it may have found, has gone" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();
    const made = 2 * v8.young_rounds.least_told;
    for ([_]bool{ true, false }) |one_was_left| {
        // The agent's pages have made much in their tasks, and what one of them made was left with it.
        memory.add(made);
        v8.young_rounds.betweenTasks(tab.isolate());
        try testing.expect(tab.pace().before_task >= made);
        const before = tab.fullCollections();
        v8.ffi.v8_Isolate_RequestGarbageCollection(tab.isolate());
        try testing.expect(tab.fullCollections() > before);
        try tab.callBinding();
        var left: Left = .{ .memory = &memory, .nodes = made / Left.bytes };
        if (one_was_left) try left.queue(&queue);

        v8.young_rounds.betweenTasks(tab.isolate());
        try testing.expectEqual(one_was_left, tab.pace().mayAsk());
        // It goes a few nodes at a time while the next page makes as many.
        while (queue.runLeft(DeferredTeardown.left_slice) != 0) {
            memory.add(DeferredTeardown.left_slice * Left.bytes / 2);
            v8.young_rounds.betweenTasks(tab.isolate());
        }
        // Then it is said: a page that has let go of all it had made does not keep what it makes, and one that has let go of nothing does.
        try testing.expect(tab.pace().last == null);
        try testing.expectEqual(one_was_left, tab.pace().mayAsk());
        memory.sub(memory.live);
    }
}

test "bst598: pages that the back/forward cache let go are due a collection once they are a part in thirty-two of the agent, and that is worth one" {
    const navigation = v8.navigation_collection;
    // MB that they hold, and all of the agent.
    for ([_]struct { usize, usize, bool }{
        .{ 5, 15, false },
        .{ 1, 16, true },
        .{ 1, 32, true },
        .{ 1, 33, false },
        .{ 3, 100, false },
        .{ 4, 100, true },
        .{ 21, 190, true },
    }) |case| {
        errdefer std.debug.print("{d} of {d} MB\n", .{ case[0], case[1] });
        try testing.expectEqual(case[2], navigation.isDue(16 * megabyte, case[0] * megabyte, case[1] * megabyte));
    }
}

test "bst598: a page that the back/forward cache lets go while a collection is under way waits for the next one" {
    var pages: v8.navigation_collection.LetGo = .{};
    try testing.expectEqual(0, pages.holds(10 * megabyte, 3));
    pages.add(3 * megabyte);
    pages.add(5 * megabyte);
    // Two of five pages.
    try testing.expectEqual(12 * megabyte, pages.holds(10 * megabyte, 3));
    pages.asked();
    try testing.expectEqual(0, pages.holds(10 * megabyte, 3));
    pages.add(2 * megabyte);
    // A host that is short of memory asks for one that is under way.
    pages.asked();
    try testing.expectEqual(0, pages.holds(10 * megabyte, 3));
    try testing.expect(pages.collected());
    try testing.expectEqual(2 * megabyte, pages.holds(0, 3));
    // V8 has one of its own.
    try testing.expect(!pages.collected());
    try testing.expectEqual(0, pages.holds(10 * megabyte, 3));
}

test "bst598: what script has dropped goes before V8 marks for a page that the back/forward cache let go" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();
    const kept = try tab.keep();
    v8.ffi.v8_Isolate_RequestGarbageCollection(tab.isolate());
    _ = protocol.runEngineTasks(tab.agent);
    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), tab.heapHeld() / 2);
    // A page has made something since. (V8 has a young one to run from the first object on.)
    memory.add(megabyte);
    defer memory.sub(megabyte);
    try tab.callBinding();
    const young = v8.ffi.v8_Debug_MinorGCCount(tab.isolate());
    const full = tab.fullCollections();
    const sent = tab.collectionsSent();
    protocol.destroyWindowRealm(kept, .global_detached);
    v8.protocol_agents.payNavigationCollection(tab.agent);
    try testing.expectEqual(sent + 1, tab.collectionsSent());
    try testing.expectEqual(young + 1, v8.ffi.v8_Debug_MinorGCCount(tab.isolate()));
    try testing.expectEqual(full, tab.fullCollections());
    // What it found says nothing of the page that is there.
    try testing.expect(tab.pace().last == null and tab.pace().mayAsk());
}

test "bst598: a page that the back/forward cache lets go is collected in steps, and those that go meanwhile together" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var memory: ExternalMemory = .{};
    var tab = try Tab.open(&queue, &memory);
    defer tab.close();
    var kept: [4]runtime.Context = undefined;
    for (&kept) |*page| page.* = try tab.keep();
    v8.ffi.v8_Isolate_RequestGarbageCollection(tab.isolate());
    _ = protocol.runEngineTasks(tab.agent);
    const sent = tab.collectionsSent();

    // An agent that holds little has none: it waits.
    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), 2 * tab.heapHeld());
    protocol.destroyWindowRealm(kept[0], .global_detached);
    v8.protocol_agents.payNavigationCollection(tab.agent);
    try testing.expectEqual(sent, tab.collectionsSent());
    try testing.expectEqual(1, tab.letGo().waiting.count);

    v8.protocol_agents.setNavigationCollectionThreshold(tab.isolate(), tab.heapHeld() / 2);
    const full = tab.fullCollections();
    protocol.destroyWindowRealm(kept[1], .global_detached);
    v8.protocol_agents.payNavigationCollection(tab.agent);
    try testing.expectEqual(sent + 1, tab.collectionsSent());
    // V8 marks beside the page, and has taken nothing yet. Those that go meanwhile ask for no other.
    try testing.expectEqual(full, tab.fullCollections());
    protocol.destroyWindowRealm(kept[2], .global_detached);
    v8.protocol_agents.payNavigationCollection(tab.agent);
    protocol.destroyWindowRealm(kept[3], .global_detached);
    v8.protocol_agents.payNavigationCollection(tab.agent);
    try testing.expectEqual(sent + 1, tab.collectionsSent());
    const waiting: @import("give_up").Deadline = .default();
    while (tab.fullCollections() == full) {
        if (!waiting.on("the collection ends")) return error.NoCollection;
        _ = protocol.runEngineTasks(tab.agent);
    }
    // They have the next, both.
    while (tab.collectionsSent() == sent + 1) {
        if (!waiting.on("the next collection")) return error.NoCollection;
        _ = protocol.runEngineTasks(tab.agent);
    }
    try testing.expectEqual(0, tab.letGo().waiting.count);
    try testing.expectEqual(sent + 2, tab.collectionsSent());
}
