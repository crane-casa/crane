//! Counting the global handles a script keeps, per round, in an agent of the
//! test's own: V8's used global handle bytes for the agent's isolate - every
//! Global of the agent, whoever made it, and nothing of any other Browser of
//! the process (docs/testing/test-variant-findings-2026-11-02.tsv M2) - read
//! once all that nobody holds was collected (`collectAll`), over one handle's
//! bytes.
//! Shared by the tests that pin what a script, a stream or an iterator keeps
//! (async_iterable_release_test.zig, streams_settled_promise_handles_test.zig).

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(r.allocator, r) catch null;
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

const no_hooks: protocol.HostHooks = .{};

/// The completion value, as a string, of `source` evaluated in `realm` as a
/// classic script, which must report nothing. OWNED: testing.allocator.free.
pub fn evalOwned(realm: runtime.Context, source: []const u8) ![]u8 {
    var reports: Reports = .{};
    const answer = try protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter());
    if (reports.count == 0) return answer;
    testing.allocator.free(answer);
    return error.ScriptThrew;
}

/// Evaluate `source` in `realm` as a classic script; its completion value,
/// as a string, must be `expected`, and it must report nothing.
pub fn expectEval(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const answer = try evalOwned(realm, source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

/// An agent of the test's own and a Window realm in it. `end` ends both.
pub const Page = struct {
    scope: runtime.BrowserScope,
    agent: *protocol.Agent,
    realm: runtime.Context,

    allocator: std.mem.Allocator,

    pub fn start(self: *Page, origin: []const u8) !void {
        return self.startWith(origin, std.heap.c_allocator);
    }

    /// `start`, with what the agent, its realms and their objects allocate
    /// coming from `allocator`.
    pub fn startWith(self: *Page, origin: []const u8, allocator: std.mem.Allocator) !void {
        test_process.start();
        interfaces.process_hooks.startHooksForTest();
        self.allocator = allocator;
        self.scope = runtime.BrowserScope.init(allocator);
        errdefer self.scope.deinit();
        self.agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = allocator });
        errdefer protocol.destroyAgent(self.agent);
        self.realm = try self.newRealm(origin);
    }

    /// Another Window realm in the page's agent. OWNED: destroyWindowRealm.
    pub fn newRealm(self: *Page, origin: []const u8) !runtime.Context {
        return protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = self.agent,
            .allocator = self.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = origin,
            .browser_scope = &self.scope,
            .create_global_object = WindowHost.createGlobalObject,
        });
    }

    pub fn isolate(self: *const Page) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    pub fn end(self: *Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
        self.scope.deinit();
    }
};

/// All that nobody holds goes, and is finalized. A critical memory notice
/// first: it ends the compiles under way, lets go of what the adapter keeps
/// between calls and drains every queue. Its collection looks at the machine's
/// stack, as one that runs under a task's native code has to: each word there
/// that reads like the address of an object of the C++ heap is taken for a
/// reference to it. A word that a call left behind is none, and one run counted
/// an object that nobody held for it (GitHub #1056). So a collection that looks
/// at no word of the stack comes after it - V8's own tests of handles collect
/// with EmbedderStackState::kNoHeapPointers - and then the one that a host may
/// ask for, at whose end everything the second one found has ended.
fn collectAll(agent: *protocol.Agent) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    protocol.notifyMemoryPressure(agent, .critical);
    ffi.v8_Isolate_Enter(isolate);
    ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
    ffi.v8_Isolate_Exit(isolate);
    protocol.requestGarbageCollection(agent);
}

/// The global handles `source` - a script whose completion value is 'ok' -
/// run `rounds` times in `realm`, leaves behind once collected; each round
/// is followed by four microtask checkpoints.
pub fn handlesLeftBy(agent: *protocol.Agent, realm: runtime.Context, source: []const u8, rounds: usize) !i64 {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    return @divTrunc(try handleBytesLeftBy(agent, realm, source, rounds), try handleBytes(realm, isolate));
}

/// The bytes of V8's handle tables `source` leaves behind, as `handlesLeftBy`
/// counts handles: a v8::Global is `handleBytes` of them (32), and a traced
/// reference - how the wrapper cache holds a non-node platform object's
/// wrapper, and a node its own (lane wrap1 b3, the wrapper redesign's P4) -
/// is 16.
pub fn handleBytesLeftBy(agent: *protocol.Agent, realm: runtime.Context, source: []const u8, rounds: usize) !i64 {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    try expectEval(realm, source, "ok");
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(agent);
    collectAll(agent);
    const before: i64 = @intCast(ffi.v8_Isolate_GetGlobalHandleBytes(isolate));
    for (0..rounds) |_| {
        try expectEval(realm, source, "ok");
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(agent);
    }
    collectAll(agent);
    collectAll(agent);
    const after: i64 = @intCast(ffi.v8_Isolate_GetGlobalHandleBytes(isolate));
    return after - before;
}

/// `handleBytesLeftBy` per round, rounded to the nearest byte.
pub fn handleBytesPerRound(agent: *protocol.Agent, realm: runtime.Context, source: []const u8, rounds: usize) !i64 {
    const left = try handleBytesLeftBy(agent, realm, source, rounds);
    const n: i64 = @intCast(rounds);
    return @divFloor(left * 2 + n, n * 2);
}

/// `handlesLeftBy` per round, rounded to the nearest handle.
pub fn handlesPerRound(agent: *protocol.Agent, realm: runtime.Context, source: []const u8, rounds: usize) !i64 {
    const left = try handlesLeftBy(agent, realm, source, rounds);
    const n: i64 = @intCast(rounds);
    return @divFloor(left * 2 + n, n * 2);
}

/// One global handle's bytes in `isolate`: a value of `realm` held beside
/// another (the first evaluation's own one-time handles made by then), then
/// let go.
pub fn handleBytes(realm: runtime.Context, isolate: *ffi.Isolate) !i64 {
    var reports: Reports = .{};
    const first = try protocol.evaluateClassicScript(realm, .{ .utf8 = "({})" }, "", null, reports.reporter());
    defer first.release();
    const before = ffi.v8_Isolate_GetGlobalHandleBytes(isolate);
    const held = try protocol.evaluateClassicScript(realm, .{ .utf8 = "({})" }, "", null, reports.reporter());
    const holding = ffi.v8_Isolate_GetGlobalHandleBytes(isolate);
    held.release();
    try testing.expect(holding > before);
    return @intCast(holding - before);
}
