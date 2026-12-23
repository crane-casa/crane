//! An agent's end collects its heap while a finalizer is armed, and not at all
//! when none is (GitHub #823).
//!
//! The end collected twice, and V8 repeats a requested collection until its
//! roots stand still, twice at the least: four full collections of a heap that
//! is thrown away right after. For a worker that was started, answered one
//! message and was terminated they were 4 million of its 12.7 million
//! instructions, and ran nothing: no finalizer was armed by then, as each
//! realm's end releases what its wrappers and its promise reactions hold.
//!
//! What the collections are for stays: a finalizer still armed when an agent
//! ends runs before the end returns, once, and so does one an earlier
//! collection queued, one the end's own microtasks arm, and one another
//! finalizer arms.
//!
//! What decides is the isolate's count of its weak records, so the tests read
//! what the end decided (ffi.FinalizerSliceStats.last_collections). A Debug
//! build, which these tests are, collects either way, and stops the process
//! where a collection finds a finalizer the count did not know.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const agents = v8.protocol_agents;
const inline_task_loop = @import("inline_task_loop.zig");

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const no_hooks: engine.HostHooks = .{};

/// An object nothing else names, and the finalizer armed on it.
const Finalizer = struct {
    object: ?*ffi.Object = null,
    ran: usize = 0,

    fn make(self: *Finalizer, realm: runtime.Context) !void {
        const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx.?));
        self.* = .{ .object = ffi.v8_Object_NewWithNullPrototype(context) orelse return error.ObjectCreationFailed };
    }

    fn arm(self: *Finalizer) void {
        ffi.v8_Global_SetWeakFinalizer(@ptrCast(self.object.?), self, null, finalize);
    }

    /// The owner lets the handle go, and the arm with it.
    fn release(self: *Finalizer) void {
        if (self.object) |object| ffi.v8_Object_Dispose(object);
        self.object = null;
    }

    fn finalize(data: ?*anyopaque, _: usize) callconv(.c) void {
        const self: *Finalizer = @ptrCast(@alignCast(data.?));
        self.ran += 1;
        self.release();
    }

    /// A microtask, or another's finalizer, that arms.
    fn armLater(data: ?*anyopaque) callconv(.c) void {
        const self: *Finalizer = @ptrCast(@alignCast(data.?));
        self.arm();
    }
};

/// A finalizer that arms another as it runs.
const Chained = struct {
    first: Finalizer = .{},
    next: Finalizer = .{},

    fn finalize(data: ?*anyopaque, _: usize) callconv(.c) void {
        const self: *Chained = @ptrCast(@alignCast(data.?));
        self.first.ran += 1;
        self.first.release();
        self.next.arm();
    }
};

fn slicesOf(isolate: *ffi.Isolate) ffi.FinalizerSliceStats {
    var stats: ffi.FinalizerSliceStats = undefined;
    ffi.v8_Debug_FinalizerSlices(isolate, &stats);
    return stats;
}

/// A worker's agent and its realm, which has run a script and answered a
/// promise job; its end in the steps engine.destroyAgent takes.
const Agent = struct {
    agent: *engine.Agent = undefined,
    realm: runtime.Context = undefined,

    fn begin(self: *Agent) !void {
        self.agent = try engine.createAgent(.{ .can_block = true, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = testing.allocator });
        errdefer engine.destroyAgent(self.agent);
        const made = try engine.createWorkerRealm(self.agent, &.{ .agent_cluster_cross_origin_isolated = true, .url = "https://evt657-r10.test/worker.js", .timer = null, .event_loop = inline_task_loop.eventLoop(), .allocator = testing.allocator });
        self.realm = made.realm;
        errdefer self.endRealm();
        const source = "globalThis.kept = [1, 2, 3].map((n) => ({ n })); addEventListener('message', (e) => e.type); Promise.resolve().then(() => { kept.push(new Event('x')); }); new Promise(() => {}).then(() => {});";
        const held = try engine.evaluateClassicScript(self.realm, .{ .utf8 = source }, "evt657-r10.js", null, .{ .report = ignore });
        held.release();
    }

    fn isolate(self: *const Agent) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn endRealm(self: *Agent) void {
        engine.destroyWorkerRealm(self.realm, null, null);
    }

    /// Ends the realm, then the agent: for how many of the end's two rounds
    /// a finalizer was still armed, so that it collected.
    fn end(self: *Agent) u64 {
        self.endRealm();
        const ending = self.isolate();
        const entered_for_life = agents.enteredForLife(ending);
        agents.endAgent(self.agent);
        const collections = slicesOf(ending).last_collections;
        if (entered_for_life) ffi.v8_Isolate_Exit(ending);
        v8.worker_realm.destroyAgent(self.agent);
        return collections;
    }
};

/// `body` on a thread of its own, in a process an engine test needs.
fn onThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
            defer own_runtime.end();
            interfaces.process_hooks.startHooksForTest();
            try body();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&result});
    thread.join();
    try result;
}

test "an agent with no finalizer armed ends with no collection of its heap" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            try testing.expectEqual(@as(u64, 0), agent.end());
        }
    }.body);
}

test "a finalizer its owner released before the agent's end asks for no collection" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            const before = slicesOf(agent.isolate()).weak_records;
            var finalizer: Finalizer = .{};
            try finalizer.make(agent.realm);
            finalizer.arm();
            try testing.expectEqual(before + 1, slicesOf(agent.isolate()).weak_records);
            finalizer.release();
            try testing.expectEqual(before, slicesOf(agent.isolate()).weak_records);
            try testing.expectEqual(@as(u64, 0), agent.end());
            try testing.expectEqual(@as(usize, 0), finalizer.ran);
        }
    }.body);
}

test "a finalizer armed when its agent ends runs before the end returns, once" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            var finalizers: [3]Finalizer = @splat(.{});
            for (&finalizers) |*finalizer| {
                try finalizer.make(agent.realm);
                finalizer.arm();
            }
            try testing.expectEqual(@as(u64, 1), agent.end());
            for (&finalizers) |*finalizer| try testing.expectEqual(@as(usize, 1), finalizer.ran);
        }
    }.body);
}

test "a finalizer an earlier collection queued runs at its agent's end, which collects for it no more" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            var finalizer: Finalizer = .{};
            try finalizer.make(agent.realm);
            finalizer.arm();
            ffi.v8_Isolate_RequestGarbageCollectionOwing(agent.isolate());
            try testing.expectEqual(@as(usize, 0), finalizer.ran);
            try testing.expectEqual(@as(u64, 0), agent.end());
            try testing.expectEqual(@as(usize, 1), finalizer.ran);
        }
    }.body);
}

test "a finalizer the end's own microtasks arm runs before the end returns" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            var finalizer: Finalizer = .{};
            try finalizer.make(agent.realm);
            ffi.v8_Isolate_EnqueueMicrotask(agent.isolate(), @ptrCast(&Finalizer.armLater), &finalizer);
            try testing.expectEqual(@as(u64, 1), agent.end());
            try testing.expectEqual(@as(usize, 1), finalizer.ran);
        }
    }.body);
}

test "a finalizer another one arms as it runs at the end runs too" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = .{};
            try agent.begin();
            var chained: Chained = .{};
            try chained.first.make(agent.realm);
            try chained.next.make(agent.realm);
            ffi.v8_Global_SetWeakFinalizer(@ptrCast(chained.first.object.?), &chained, null, Chained.finalize);
            try testing.expectEqual(@as(u64, 2), agent.end());
            try testing.expectEqual(@as(usize, 1), chained.first.ran);
            try testing.expectEqual(@as(usize, 1), chained.next.ran);
        }
    }.body);
}
