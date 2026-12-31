//! The threads that V8's own work runs on, in the process of a page (GitHub #691): one that is copied has none until it is (engine.holdThreads), and one in a
//! container that allows so many and no more may get none. What V8 has for them is done all the same: later, or by the agent's own thread.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const clock = @import("clock");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

/// The first phase of a TurboFan compile, on the thread that does it (page_realm_operations_test.zig `turbofan_phase`).
const compile = "TurbofanEarlyGraphTrimming";

const Page = struct {
    agent: *engine.Agent,
    realm: runtime.Context,

    fn start() !Page {
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer engine.destroyAgent(agent);
        return .{ .agent = agent, .realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.heap.c_allocator, .from_snapshot = false, .timer = null, .origin = "https://held.test", .global_this = .new_window_proxy, .create_global_object = createGlobal }) };
    }

    fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(realm.allocator, realm) catch null;
    }

    fn end(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
    }

    fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

    fn expect(self: Page, expected: []const u8, source: []const u8) !void {
        const got = try engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "held.js", null, testing.allocator, .{ .report = report });
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

test "what a page draws at random costs its process no more for how many copies there were before it" {
    if (comptime engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
    defer engine.destroyAgent(agent);
    const before = engine.heapStatistics(agent).used;
    // Its seed is its own.
    try testing.expect(engine.agentCopied(agent));
    const more = engine.heapStatistics(agent).used -| before;
    if (more > 4096) {
        std.debug.print("the hundred-thousandth copy's heap has {d} bytes more than its process gave it\n", .{more});
        return error.EachCopyPaysForTheOnesBefore;
    }
    // One that has drawn by then: every copy of such a process would draw what this one does.
    try testing.expect(!engine.agentCopied(agent));
}

fn compilesBeside() bool {
    const flags = v8.snapshot_loader.RUNTIME_V8_FLAGS;
    return std.mem.indexOf(u8, flags, "--jitless") == null and std.mem.indexOf(u8, flags, "--no-concurrent-recompilation") == null;
}

test "an engine whose threads were held as its agent was made compiles on them once they are not" {
    if (comptime engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    if (!compilesBeside()) return error.SkipZigTest;
    // As in the process that a page's is a copy of. (Another test's agent in this process may have had V8 make its compilers' work already.)
    engine.holdThreads();
    const page = page: {
        errdefer ffi.v8_Platform_HoldWorkers(false);
        test_process.start();
        break :page try Page.start();
    };
    defer page.end();
    // (It has a page already, which has drawn.)
    _ = engine.agentCopied(page.agent);
    ffi.v8_test_CompileSyncPoint_BlockAt(compile, 60_000);
    defer _ = ffi.v8_test_CompileSyncPoint_Resume(compile);
    try page.expect("ran", "globalThis.hot = (n) => { let s = 0; for (let i = 0; i < n; i++) s = (s + i * 3) | 0; return s; }; for (let k = 0; k < 20000; k++) hot(1000); 'ran'");
    if (!ffi.v8_test_CompileSyncPoint_WaitUntilBlocked(compile, 30_000)) return error.V8CompilesNothing;
}

/// How many threads this process has: proc_pid_stat(5), field 20.
fn threadCount() !u32 {
    var buffer: [1024]u8 = undefined;
    const text = try std.Io.Dir.cwd().readFile(testing.io, "/proc/self/stat", &buffer);
    var fields = std.mem.tokenizeScalar(u8, text[std.mem.lastIndexOfScalar(u8, text, ')').? + 1 ..], ' ');
    for (3..20) |_| _ = fields.next();
    return std.fmt.parseInt(u32, fields.next().?, 10);
}

test "an engine whose threads are held has the rate of the processor's clock asked for beside its agent's start, and no thread more once there is an agent (GitHub #2330)" {
    // Everywhere else the rate is read, and nobody sleeps for it.
    if (builtin.cpu.arch != .x86_64 or builtin.os.tag != .linux) return error.SkipZigTest;
    // (Where another test in this process has started V8, it was asked for then.)
    if (ffi.v8_Platform_IsInitialized()) return error.SkipZigTest;
    const before = try threadCount();
    engine.holdThreads();
    const page = page: {
        errdefer ffi.v8_Platform_HoldWorkers(false);
        test_process.start();
        break :page try Page.start();
    };
    defer page.end();
    // From here on the process may be copied, and is not where it has a thread that nobody knows of.
    const asked = ffi.v8_test_Platform_ClockRateAsked();
    const after = try threadCount();
    _ = engine.agentCopied(page.agent);
    try testing.expect(asked);
    try testing.expectEqual(before, after);
}

/// The system gives this process, and every other of its user, no thread more, until `end`.
const NoThreads = struct {
    before: std.c.rlimit,

    /// SkipZigTest: this user may have as many as it likes.
    fn begin() !NoThreads {
        if (comptime builtin.os.tag != .linux) return error.SkipZigTest;
        var self: NoThreads = undefined;
        if (std.c.getrlimit(.NPROC, &self.before) != 0) return error.NoLimit;
        try set(.{ .cur = 1, .max = self.before.max });
        const thread = std.Thread.spawn(.{}, nothing, .{}) catch return self;
        thread.join();
        self.end();
        return error.SkipZigTest;
    }

    fn end(self: NoThreads) void {
        set(self.before) catch @panic("the limit of threads stays as the test had it");
    }

    fn set(limit: std.c.rlimit) !void {
        if (std.c.setrlimit(.NPROC, &limit) != 0) return error.NoLimit;
    }

    fn nothing() void {}
};

test "an engine that gets no thread collects, and compiles what it must, on its agent's own, and takes the first that there is" {
    // (Before V8 has started: another test in this process may have had it make its threads already.)
    const none: NoThreads = try .begin();
    var is_over = false;
    defer if (!is_over) none.end();
    // (As a page's process starts it.)
    try engine.initializeEngine(.{ .most_threads = 2 });
    test_process.start();
    const page = try Page.start();
    defer page.end();
    try page.expect("1999", "let kept; for (let r = 0; r < 200; r++) { kept = []; for (let i = 0; i < 2000; i++) kept.push({ i, r }); } String(kept[1999].i)");
    for (0..2) |_| engine.requestGarbageCollection(page.agent);
    // (module (func (export "inc") (param i32) (result i32) local.get 0 i32.const 1 i32.add)): V8 has a thread of its own do this, or none.
    try page.expect("begun", "globalThis.settled = 'no'; WebAssembly.compile(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 6, 1, 96, 1, 127, 1, 127, 3, 2, 1, 0, 7, 7, 1, 3, 105, 110, 99, 0, 0, 10, 9, 1, 7, 0, 32, 0, 65, 1, 106, 11])).then((m) => { settled = String(m instanceof WebAssembly.Module) }, (e) => { settled = String(e) }); 'begun'");
    try waitFor(page, "true", "settled");
    try page.expect("2000", "String(kept.length)");
    // Each time that it collects one of its compilers begins anew, and offers its work to the threads again (V8's MaglevConcurrentDispatcher::
    // AwaitCompileJobs): of what waits for them there are so many pieces and no more.
    for (0..100) |_| {
        try page.expect("2000", "for (let r = 0; r < 20; r++) { kept = []; for (let i = 0; i < 2000; i++) kept.push({ i, r }); } String(kept.length)");
        engine.requestGarbageCollection(page.agent);
    }
    const waits = ffi.v8_test_Platform_WaitingForWorkers();
    if (waits > 64 + 8) {
        std.debug.print("{d} pieces of work wait for a thread\n", .{waits});
        return error.WorkPilesUp;
    }
    none.end();
    is_over = true;
    if (!compilesBeside()) return;
    // Its compilers have one from the next time that it is asked for.
    ffi.v8_test_CompileSyncPoint_BlockAt(compile, 120_000);
    defer _ = ffi.v8_test_CompileSyncPoint_Resume(compile);
    try page.expect("ran", "globalThis.hot = (n) => { let s = 0; for (let i = 0; i < n; i++) s = (s + i * 3) | 0; return s; }; for (let k = 0; k < 20000; k++) hot(1000); 'ran'");
    const waiting: give_up.Deadline = .default();
    while (!ffi.v8_test_CompileSyncPoint_WaitUntilBlocked(compile, 50)) {
        _ = engine.runEngineTasks(page.agent);
        // (V8's compilers come one after the other: what the first has made is used as the function runs again, and so gets hot for the next.)
        try page.expect("ran", "for (let k = 0; k < 1000; k++) hot(1000); 'ran'");
        try waiting.check("a compile on a thread of its own");
    }
}

fn waitFor(page: Page, expected: []const u8, expression: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        _ = engine.runEngineTasks(page.agent);
        try engine.performMicrotaskCheckpoint(page.agent);
        const got = try engine.evaluateClassicScriptToString(page.realm, .{ .utf8 = expression }, "held.js", null, testing.allocator, .{ .report = Page.report });
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, expected)) return;
        if (!waiting.on("what the engine does by itself")) return testing.expectEqualStrings(expected, got);
        clock.sleep(2 * std.time.ns_per_ms);
    }
}
