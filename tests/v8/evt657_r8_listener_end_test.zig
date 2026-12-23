//! The end of an agent whose host hears its promise jobs' exceptions (GitHub
//! #753) takes V8's message listener off before it collects.
//!
//! V8 keeps its message listener's address in a Foreign, whose entry holds a
//! segment of the isolate's external pointer table: 8,192 entries, swept by
//! every full collection. An agent's end makes four of those, so a worker's
//! whole life cost 1.09 million instructions more - 7.7% of a worker started
//! and stopped - for a listener that hears nothing any more by then. The
//! agent's end takes the listener off first, with its other hooks.
//!
//! That repair took back half. The Foreign is made in the young generation,
//! whose external pointers have a space of their own: in a worker's isolate it
//! is the only one there, so V8 makes that space's first segment for it, and
//! the end's first collection sweeps the segment and frees it - 485,000
//! instructions of a worker's life, 3.8%. So a worker's agent is given its
//! listener before its first microtask runs, and the tests from the third on
//! say when that is, and that V8 prints nothing before it either.
//!
//! The agents here are workers', with a worker's realm: a window's realm brings
//! young external pointers of its own, and with them the segment, whoever
//! listens.
//!
//! The first test asks V8 whether it still has the listener, and counts no
//! instructions: a collection's work is shared with V8's helper threads, so
//! what the ending thread does of it is whatever a busy host left it to do -
//! 2.5 million one time, 6.8 million the next (GitHub #834).
//!
//! V8 prints an exception nobody hears to standard output, where a page's
//! dump goes. It prints for a list of listeners with no place in it, and a
//! listener that is taken off leaves its place, empty: the second test pins
//! that, with an agent that never had one as its control.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const inline_task_loop = @import("inline_task_loop.zig");

const Heard = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, _: runtime.Context, _: *const engine.ErrorInfo) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        self.count += 1;
    }
};

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluate(realm: runtime.Context, source: []const u8) !void {
    const held = try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "evt657-r8.js", null, .{ .report = ignore });
    held.release();
}

const hearing: engine.HostHooks = .{ .reportPromiseJobException = Heard.report };
const deaf: engine.HostHooks = .{};

/// A worker's agent and its realm, which has run a script.
const Agent = struct {
    heard: Heard = .{},
    agent: *engine.Agent = undefined,
    realm: runtime.Context = undefined,

    fn begin(self: *Agent, hooks: *const engine.HostHooks) !void {
        self.* = .{};
        self.agent = try engine.createAgent(.{ .can_block = true, .from_snapshot = false, .hooks = hooks, .host = &self.heard, .allocator = testing.allocator });
        errdefer engine.destroyAgent(self.agent);
        const made = try engine.createWorkerRealm(self.agent, &.{ .agent_cluster_cross_origin_isolated = true, .url = "https://evt657-r8.test/worker.js", .timer = null, .event_loop = inline_task_loop.eventLoop(), .allocator = testing.allocator });
        self.realm = made.realm;
        errdefer self.endRealm();
        try evaluate(self.realm, "globalThis.kept = [1, 2, 3].map((n) => ({ n }));");
    }

    fn endRealm(self: *Agent) void {
        engine.destroyWorkerRealm(self.realm, null, null);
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

/// Whether V8 tells the adapter's listener of a promise job's exception, asked
/// in a checkpoint: `ask` is the first microtask it runs, and makes a context
/// of its own, for a job of an ended realm is not run.
///
/// Script can see the listener called: it makes a string of the exception for
/// the host (v8_wrapper.cpp errorInfoOf), so it calls the Error's own
/// toString. V8 makes its message of an Error with no side effect
/// (15.7.112.43 src/execution/messages.cc MessageHandler::ReportMessage,
/// Object::NoSideEffectsToString).
const Asked = struct {
    isolate: *ffi.Isolate,
    probe: *ffi.FullGCEpilogueProbe = undefined,
    /// The isolate's full collections before the answer.
    collections: usize = 0,
    context: ?*ffi.Context = null,
    /// How often script saw the listener called.
    told: ?i32 = null,

    const job =
        \\var told = 0;
        \\{ const e = new Error('nobody hears');
        \\  e.toString = () => { told += 1; return 'heard'; };
        \\  const p = Promise.resolve(1);
        \\  p.constructor = { [Symbol.species]: class { constructor(x) { x(() => {}, () => { throw e; }); } } };
        \\  p.then(() => { throw 'the handler'; }); }
    ;

    /// Asks in the next checkpoint of `agent`'s own queue; `self` stays where
    /// it is until then.
    fn next(self: *Asked, agent: *engine.Agent) void {
        self.* = .{ .isolate = @ptrCast(@alignCast(agent)) };
        ffi.v8_Isolate_Enter(self.isolate);
        defer ffi.v8_Isolate_Exit(self.isolate);
        self.probe = ffi.v8_test_FullGCEpilogueProbe_New(self.isolate, &collected, self);
        ffi.v8_Isolate_EnqueueMicrotask(self.isolate, @ptrCast(&ask), self);
    }

    fn of(data: ?*anyopaque) *Asked {
        return @ptrCast(@alignCast(data.?));
    }

    fn collected(data: ?*anyopaque) callconv(.c) void {
        of(data).collections += 1;
    }

    fn ask(data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        ffi.v8_test_FullGCEpilogueProbe_Delete(self.probe);
        self.context = ffi.v8_Context_New(self.isolate);
        _ = self.run(job);
        // Queued after the job, so it runs after it.
        ffi.v8_Isolate_EnqueueMicrotask(self.isolate, @ptrCast(&answer), self);
    }

    fn answer(data: ?*anyopaque) callconv(.c) void {
        const self = of(data);
        self.told = self.run("told");
        if (self.context) |context| ffi.v8_Context_Dispose(context);
        self.context = null;
    }

    fn run(self: *Asked, source: []const u8) ?i32 {
        const context = self.context orelse return null;
        const text = ffi.v8_String_NewFromUtf8(self.isolate, source.ptr, @intCast(source.len)) orelse return null;
        defer ffi.v8_String_Dispose(text);
        const script = ffi.v8_Script_Compile(context, text) orelse return null;
        defer ffi.v8_Script_Dispose(script);
        const result = ffi.v8_Script_Run(context, script) orelse return null;
        defer ffi.v8_Global_Dispose(result);
        return ffi.v8_Value_Int32Value(result, context);
    }
};

/// A finalizer armed on an object nothing names. An agent's end collects its
/// heap only while one is (GitHub #823).
fn armFinalizer(realm: runtime.Context) !void {
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx.?));
    const object = ffi.v8_Object_NewWithNullPrototype(context) orelse return error.ObjectCreationFailed;
    ffi.v8_Global_SetWeakFinalizer(@ptrCast(object), object, null, struct {
        fn finalize(data: ?*anyopaque, _: usize) callconv(.c) void {
            ffi.v8_Object_Dispose(@ptrCast(data.?));
        }
    }.finalize);
}

test "an agent's end takes the listener of its promise jobs' exceptions off before it collects" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = undefined;
            try agent.begin(&hearing);
            var asked: Asked = undefined;
            {
                errdefer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                try armFinalizer(agent.realm);
                // While the agent lives V8 tells the listener, and script
                // sees it.
                asked.next(agent.agent);
                try engine.performMicrotaskCheckpoint(agent.agent);
                try testing.expectEqual(@as(?i32, 1), asked.told);
            }
            // The end's own first checkpoint, right after the two collections
            // it asks for: the finalizer is armed.
            asked.next(agent.agent);
            engine.destroyAgent(agent.agent);
            try testing.expect(asked.collections >= 2);
            try testing.expectEqual(@as(?i32, 0), asked.told);
        }
    }.body);
}

extern fn fflush(stream: ?*anyopaque) c_int;

/// What `run(realm, source)` makes the process print to its standard output.
fn printedBy(comptime run: anytype, realm: runtime.Context, comptime source: []const u8, buffer: []u8) ![]const u8 {
    var ends: [2]c_int = undefined;
    if (std.c.pipe(&ends) != 0) return error.PipeFailed;
    defer _ = std.c.close(ends[0]);
    {
        _ = fflush(null);
        const saved = std.c.dup(1);
        defer _ = std.c.close(saved);
        _ = std.c.dup2(ends[1], 1);
        _ = std.c.close(ends[1]);
        defer _ = std.c.dup2(saved, 1);
        defer _ = fflush(null);
        try run(realm, source);
    }
    const n = std.c.read(ends[0], buffer.ptr, buffer.len);
    return buffer[0..@intCast(@max(n, 0))];
}

/// A promise job that ends with an exception: its capability's reject
/// function throws.
const throwing_job =
    \\{ const p = Promise.resolve(1);
    \\p.constructor = { [Symbol.species]: class { constructor(x) { x(() => {}, () => { throw new Error('nobody hears'); }); } } };
    \\p.then(() => { throw 'the handler'; }); }
;

test "a promise job's exception is neither heard nor printed once the listener is taken off" {
    try onThread(struct {
        fn body() anyerror!void {
            var buffer: [1024]u8 = undefined;
            {
                // Never one: V8 prints it.
                var agent: Agent = undefined;
                try agent.begin(&deaf);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                const printed = try printedBy(evaluate, agent.realm, throwing_job, &buffer);
                try testing.expect(std.mem.indexOf(u8, printed, "nobody hears") != null);
            }
            var agent: Agent = undefined;
            try agent.begin(&hearing);
            defer engine.destroyAgent(agent.agent);
            defer agent.endRealm();
            try testing.expectEqualStrings("", try printedBy(evaluate, agent.realm, throwing_job, &buffer));
            try testing.expectEqual(@as(usize, 1), agent.heard.count);
            ffi.v8_Isolate_RemoveProtocolPromiseJobExceptionListener(@ptrCast(@alignCast(agent.agent)));
            try testing.expectEqualStrings("", try printedBy(evaluate, agent.realm, throwing_job, &buffer));
            try testing.expectEqual(@as(usize, 1), agent.heard.count);
        }
    }.body);
}

/// Whether V8 has `agent`'s message listener now.
fn listens(agent: *engine.Agent) bool {
    return ffi.v8_Debug_HasMessageListener(@ptrCast(@alignCast(agent)));
}

test "a worker's agent that runs no microtask is given no message listener, and one that runs one is" {
    try onThread(struct {
        fn body() anyerror!void {
            var agent: Agent = undefined;
            try agent.begin(&hearing);
            defer engine.destroyAgent(agent.agent);
            defer agent.endRealm();
            try testing.expect(!listens(agent.agent));
            // Checkpoints that find nothing to run.
            try engine.performMicrotaskCheckpoint(agent.agent);
            try evaluate(agent.realm, "kept.length");
            try testing.expect(!listens(agent.agent));
            try evaluate(agent.realm, "Promise.resolve().then(() => {});");
            try testing.expect(listens(agent.agent));
        }
    }.body);
}

fn evaluated(realm: runtime.Context, comptime source: []const u8) !engine.Owned {
    return engine.evaluateClassicScript(realm, .{ .utf8 = source }, "evt657-r8.js", null, .{ .report = ignore });
}

/// `source` in a function called from the bottom of the stack, in none of the
/// adapter's scopes: V8 performs a checkpoint of its own as the call returns
/// (kAuto).
fn called(realm: runtime.Context, comptime source: []const u8) !void {
    const function = try evaluated(realm, "(() => { " ++ source ++ " })");
    defer function.release();
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx.?));
    var threw = false;
    const result = ffi.v8_Function_CallCatching(context, @ptrCast(function.value.handle.ptr), null, 0, null, &threw) orelse return error.CallFailed;
    ffi.v8_Global_Dispose(result);
    try testing.expect(!threw);
}

/// `source` in a getter read from the bottom of the stack with no TryCatch
/// around the Get, after which V8 performs no checkpoint: what the getter
/// throws is told to V8's message listeners, or printed.
fn got(realm: runtime.Context, comptime source: []const u8) !void {
    const holder = try evaluated(realm, "({ get key() { " ++ source ++ " } })");
    defer holder.release();
    const key = try evaluated(realm, "'key'");
    defer key.release();
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx.?));
    if (ffi.v8_Object_Get(@ptrCast(holder.value.handle.ptr), context, @ptrCast(key.value.handle.ptr))) |value| ffi.v8_Global_Dispose(value);
}

test "an agent's first promise job is heard, in the host's checkpoint and in one of V8's own" {
    try onThread(struct {
        fn body() anyerror!void {
            {
                var agent: Agent = undefined;
                try agent.begin(&hearing);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                try evaluate(agent.realm, throwing_job);
                try testing.expectEqual(@as(usize, 1), agent.heard.count);
                try testing.expect(listens(agent.agent));
            }
            var agent: Agent = undefined;
            try agent.begin(&hearing);
            defer engine.destroyAgent(agent.agent);
            defer agent.endRealm();
            try called(agent.realm, throwing_job);
            // Before any checkpoint of the host's.
            try testing.expectEqual(@as(usize, 1), agent.heard.count);
            try testing.expect(listens(agent.agent));
            // Once: V8 has one listener, however many checkpoints follow.
            try evaluate(agent.realm, throwing_job);
            try called(agent.realm, throwing_job);
            try testing.expectEqual(@as(usize, 3), agent.heard.count);
        }
    }.body);
}

const throwing_getter = "throw new Error('the getter');";

test "an agent that has heard nothing yet prints nothing: not an exception that leaves an engine call, nor a job's after the agent began to end" {
    try onThread(struct {
        fn body() anyerror!void {
            var buffer: [1024]u8 = undefined;
            {
                // An agent whose host hears nothing: V8 prints it.
                var agent: Agent = undefined;
                try agent.begin(&deaf);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                const printed = try printedBy(got, agent.realm, throwing_getter, &buffer);
                try testing.expect(std.mem.indexOf(u8, printed, "the getter") != null);
            }
            {
                var agent: Agent = undefined;
                try agent.begin(&hearing);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                try testing.expectEqualStrings("", try printedBy(got, agent.realm, throwing_getter, &buffer));
                try testing.expectEqual(@as(usize, 0), agent.heard.count);
                try testing.expect(!listens(agent.agent));
            }
            // The agent's end begun: its hooks go, its listener with them,
            // and its last checkpoints may still find a job.
            inline for (.{ evaluate, called }) |run| {
                var agent: Agent = undefined;
                try agent.begin(&hearing);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                ffi.v8_Isolate_RemoveProtocolPromiseJobExceptionListener(@ptrCast(@alignCast(agent.agent)));
                try testing.expectEqualStrings("", try printedBy(run, agent.realm, throwing_job, &buffer));
                try testing.expectEqualStrings("", try printedBy(got, agent.realm, throwing_getter, &buffer));
                try testing.expectEqual(@as(usize, 0), agent.heard.count);
            }
        }
    }.body);
}
