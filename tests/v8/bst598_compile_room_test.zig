//! An agent's thread waits for the agent's compiles only while the heap has room for what they make (GitHub #1964).
//!
//! V8 puts what a compile made - the code, and the code's tables - on the agent's heap, from the compile's own thread (16.0
//! src/compiler/backend/code-generator.cc CodeGenerator::PrepareCodeOnBackground). One that finds no room there has the agent's thread collect. That thread waits
//! for the compiles before a collection that somebody asks for, and before a critical notice's (v8_wrapper.cpp `collectWithoutCompiles`), and one that waits is parked: V8
//! asks nothing of it then, and ends the process (src/heap/heap.cc TriggerAndWaitForGCFromBackgroundThread), with every page in it.
//!
//! Here a compile is held while its agent's heap has less room than compiles may need:
//! - what fills it is garbage: it is collected first, and then the agent's thread waits;
//! - it is in use: it is collected, and the agent's thread waits for nothing.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

const mb = 1024 * 1024;
const memory_limit = 32 * mb;
/// With as much in its old generation, a heap has less room than eight megabytes, and than a quarter of what it may hold.
const full = memory_limit - 6 * mb;

/// The first phase of a TurboFan compile (page_realm_operations_test.zig `turbofan_phase`). The collections of its agent go on while it is held there.
const compile = "TurbofanEarlyGraphTrimming";

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const Tab = struct {
    scope: runtime.BrowserScope,
    agent: *engine.Agent = undefined,
    realm: runtime.Context = undefined,
    /// How often the heap was at its limit.
    kills: u32 = 0,
    /// The heap's whole collections so far.
    collections: std.atomic.Value(u32) = .init(0),

    const hooks: engine.HostHooks = .{ .scriptExceededMemoryLimit = killed };

    fn killed(host: ?*anyopaque, _: *engine.Agent) void {
        const self: *Tab = @ptrCast(@alignCast(host.?));
        self.kills += 1;
    }

    fn collected(_: *ffi.Isolate, kind: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *Tab = @ptrCast(@alignCast(data.?));
        if (kind & ffi.gc_type_mark_sweep_compact != 0) _ = self.collections.fetchAdd(1, .acq_rel);
    }

    fn isolate(self: *Tab) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn start(self: *Tab) !void {
        const allocator = std.testing.allocator;
        self.* = .{ .scope = .init(allocator) };
        errdefer self.scope.deinit();
        self.agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = self, .allocator = allocator, .memory_limit = memory_limit });
        errdefer engine.destroyAgent(self.agent);
        self.realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = self.agent, .allocator = allocator, .from_snapshot = false, .timer = null, .origin = "https://room.test", .browser_scope = &self.scope, .create_global_object = createGlobal });
        ffi.v8_Isolate_AddCollectionEpilogue(self.isolate(), collected, self);
    }

    fn end(self: *Tab) void {
        ffi.v8_Isolate_RemoveCollectionEpilogue(self.isolate(), collected, self);
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.scope.deinit();
    }

    fn expect(self: *Tab, expected: []const u8, source: []const u8) !void {
        const got = try engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "room.js", null, std.testing.allocator, .{ .report = report });
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(expected, got);
    }

    /// Arrays, until the old generation is `full`. A collection puts them there; and it ends a marking that has begun, which would keep what it has seen though
    /// the page lets go of it.
    fn fill(self: *Tab) !void {
        while (ffi.v8_Isolate_OldGenerationPages(self.isolate()) < full) {
            try self.expect("more", "globalThis.filling ??= []; for (let i = 0; i < 64; i++) filling.push(new Array(8192).fill(0)); 'more'");
            engine.requestGarbageCollection(self.agent);
        }
    }

    fn holdsMuch(self: *Tab) bool {
        var limit: usize = 0;
        var bytes: usize = 0;
        ffi.v8_Isolate_HeapSizeLimit(self.isolate(), &limit, &bytes);
        return bytes > memory_limit / 2;
    }
};

/// Another thread, which sees whether the agent's thread waits, and lets the compile go on then, or once that thread has come back.
const Watcher = struct {
    tab: *Tab,
    waits_before: u64,
    came_back: std.atomic.Value(bool) = .init(false),
    /// The agent's thread waited for the compile, when the heap had been collected so often.
    waited: ?u32 = null,

    fn run(self: *Watcher) void {
        while (!self.came_back.load(.acquire)) {
            if (ffi.v8_Debug_ConcurrentCompileEnds(self.tab.isolate()) != self.waits_before) {
                self.waited = self.tab.collections.load(.acquire);
                break;
            }
            std.Thread.yield() catch {};
        }
        _ = ffi.v8_test_CompileSyncPoint_Resume(compile);
    }
};

const Collection = enum {
    /// Somebody asks for it: a client, a test, an agent that ends.
    requested,
    /// The one of a navigation, and of a system that is short of memory.
    critical_notice,

    fn make(self: Collection, tab: *Tab) void {
        switch (self) {
            .requested => engine.requestGarbageCollection(tab.agent),
            .critical_notice => engine.notifyMemoryPressure(tab.agent, .critical),
        }
    }
};

const Filling = enum { garbage, in_use };

fn collectsBesideACompile(collection: Collection, filling: Filling) !void {
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    const flags = v8.snapshot_loader.RUNTIME_V8_FLAGS;
    if (std.mem.indexOf(u8, flags, "--jitless") != null or std.mem.indexOf(u8, flags, "--no-concurrent-recompilation") != null) return error.SkipZigTest;
    test_process.start();
    var tab: Tab = undefined;
    try tab.start();
    defer tab.end();
    try tab.fill();

    // Two minutes at most: a compile that nobody lets go goes on by itself.
    ffi.v8_test_CompileSyncPoint_BlockAt(compile, 120_000);
    var held = true;
    defer if (held) {
        _ = ffi.v8_test_CompileSyncPoint_Resume(compile);
    };
    try tab.expect("ran", "globalThis.hot = (n) => { let s = 0; for (let i = 0; i < n; i++) s = (s + i * 3) | 0; return s; }; for (let k = 0; k < 20000; k++) hot(1000); 'ran'");
    if (!ffi.v8_test_CompileSyncPoint_WaitUntilBlocked(compile, 60_000)) return error.V8CompilesNothing;
    if (filling == .garbage) try tab.expect("let go", "filling = null; 'let go'");
    try std.testing.expect(tab.holdsMuch());

    tab.collections.store(0, .release);
    var watcher: Watcher = .{ .tab = &tab, .waits_before = ffi.v8_Debug_ConcurrentCompileEnds(tab.isolate()) };
    held = false;
    const thread = try std.Thread.spawn(.{}, Watcher.run, .{&watcher});
    collection.make(&tab);
    watcher.came_back.store(true, .release);
    thread.join();

    try std.testing.expect(tab.collections.load(.acquire) > 0);
    switch (filling) {
        .garbage => {
            if ((watcher.waited orelse return error.ItWaitedForNoCompile) == 0) return error.ItWaitedBeforeItHadCollected;
            try std.testing.expect(!tab.holdsMuch());
        },
        .in_use => {
            try std.testing.expectEqual(null, watcher.waited);
            try std.testing.expect(tab.holdsMuch());
        },
    }
    try std.testing.expectEqual(0, tab.kills);
    try tab.expect("42", "String(6 * 7)");
}

test "a collection that a client asks for takes what fills the heap before it waits for a compile" {
    try collectsBesideACompile(.requested, .garbage);
}

test "a collection that a client asks for waits for no compile while the heap is full of what is in use" {
    try collectsBesideACompile(.requested, .in_use);
}

test "a critical notice's collection takes what fills the heap before it waits for a compile" {
    try collectsBesideACompile(.critical_notice, .garbage);
}

test "a critical notice's collection waits for no compile while the heap is full of what is in use" {
    try collectsBesideACompile(.critical_notice, .in_use);
}
