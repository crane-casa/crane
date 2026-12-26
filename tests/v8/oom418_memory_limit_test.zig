//! An agent whose script reaches its memory limit is killed, never the
//! process (GH #418, lane oom418).
//!
//! A page running `function step(){ return Promise.resolve().then(step) }
//! step()` grew its isolate to about 1.4 GB in 10 s and the whole process
//! aborted ("Fatal JavaScript out of memory: Ineffective mark-compacts near
//! heap limit", inside MicrotaskQueue::PerformCheckpoint). HTML 8.1.4.5
//! "Killing scripts" lets a user agent impose memory limits and abort a
//! script that exceeds one without an exception; V8 offers the moment
//! (Isolate::AddNearHeapLimitCallback) and Node ends a Worker whose isolate
//! reaches its resourceLimits there (v24.12.0 src/node_worker.cc
//! Worker::NearHeapLimit: TerminateExecution, and the limit raised so the
//! collection in progress can finish).
//!
//! Each test makes an agent with a small limit (engine.AgentOptions.
//! memory_limit) and a Window realm on std.testing.allocator, on a thread of
//! its own, and a bystander agent on another thread that keeps running
//! script the whole time. What a test checks:
//! - the process lives (at main it aborted: the red);
//! - the host hears it once (HostHooks.scriptExceededMemoryLimit);
//! - the agent runs no script again - not a classic script, not a callback;
//! - the bystander's every script ran, during and after;
//! - the agent's end frees everything (std.testing.allocator: a leak fails).

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

const mb = 1024 * 1024;
/// The limit of the agent under test: a few times what a fresh Window realm
/// takes, so the runaway script reaches it in well under a second.
const memory_limit = 32 * mb;

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluate(realm: runtime.Context, source: []const u8) engine.Error!engine.Owned {
    return engine.evaluateClassicScript(realm, .{ .utf8 = source }, "oom418.js", null, .{ .report = report });
}

/// What the agent's host heard.
const Heard = struct {
    limit_calls: std.atomic.Value(u32) = .init(0),

    fn exceeded(host: ?*anyopaque, _: *engine.Agent) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        _ = self.limit_calls.fetchAdd(1, .monotonic);
    }
};

const limited_hooks: engine.HostHooks = .{ .scriptExceededMemoryLimit = Heard.exceeded };
const no_hooks: engine.HostHooks = .{};

/// An agent of another thread that runs a small script over and over while
/// the agent under test runs away, and after: every run must give its value.
const Bystander = struct {
    stop: std.atomic.Value(bool) = .init(false),
    started: std.atomic.Value(bool) = .init(false),
    /// Its thread has returned (`failure` is set by then).
    done: std.atomic.Value(bool) = .init(false),
    runs: std.atomic.Value(u32) = .init(0),
    /// Read only after the thread is joined.
    failure: ?anyerror = null,

    fn run(self: *Bystander) void {
        self.steps() catch |err| {
            self.failure = err;
        };
        self.started.store(true, .release);
        self.done.store(true, .release);
    }

    fn steps(self: *Bystander) !void {
        test_process.start();
        var scope = runtime.BrowserScope.init(std.heap.c_allocator);
        defer scope.deinit();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .allocator = std.heap.c_allocator });
        defer engine.destroyAgent(agent);
        const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.heap.c_allocator, .from_snapshot = false, .timer = null, .origin = "https://bystander.test", .browser_scope = &scope, .create_global_object = createGlobal });
        defer engine.destroyWindowRealm(realm, .global_detached);
        while (true) {
            const got = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = "Promise.resolve().then(() => 0); [1, 2, 3].map((x) => x * 2).join()" }, "bystander.js", null, std.testing.allocator, .{ .report = report });
            defer std.testing.allocator.free(got);
            if (!std.mem.eql(u8, got, "2,4,6")) return error.BystanderScriptGaveAnotherValue;
            _ = self.runs.fetchAdd(1, .acq_rel);
            self.started.store(true, .release);
            if (self.stop.load(.acquire)) break;
        }
    }
};

/// `body` in an agent with `memory_limit` and a Window realm on
/// std.testing.allocator, on a thread of its own, while a bystander agent
/// runs script on another; the bystander runs after `body` too, and stops
/// only once the agent under test has ended.
fn withRunaway(comptime body: fn (*engine.Agent, runtime.Context, *Heard) anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            // A Browser scope of its own (not the process's standalone one,
            // which the bystander's thread may read meanwhile).
            var scope = runtime.BrowserScope.init(std.testing.allocator);
            defer scope.deinit();
            var heard: Heard = .{};
            const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &limited_hooks, .host = &heard, .allocator = std.testing.allocator, .memory_limit = memory_limit });
            defer engine.destroyAgent(agent);
            const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://oom418.test", .browser_scope = &scope, .create_global_object = createGlobal });
            defer engine.destroyWindowRealm(realm, .global_detached);
            try body(agent, realm, &heard);
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    var bystander: Bystander = .{};
    const bystander_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Bystander.run, .{&bystander});
    var joined = false;
    defer if (!joined) {
        bystander.stop.store(true, .release);
        bystander_thread.join();
    };
    while (!bystander.started.load(.acquire)) std.Thread.yield() catch {};
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    const runs_at_end = bystander.runs.load(.acquire);
    try result;
    // The bystander ran on after the agent under test had ended.
    while (bystander.runs.load(.acquire) < runs_at_end + 10 and !bystander.done.load(.acquire)) std.Thread.yield() catch {};
    bystander.stop.store(true, .release);
    bystander_thread.join();
    joined = true;
    if (bystander.failure) |err| return err;
}

/// `noteRun()`: counts in `Notes.runs`, the native side of every statement
/// a test asks the agent to run after its limit - so "it did not run" is a
/// count that did not move, not only an error.
const Notes = struct {
    runs: u32 = 0,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Notes = @ptrCast(@alignCast(data.?));
        self.runs += 1;
        return .undefined;
    }

    fn define(self: *Notes, realm: runtime.Context, function: *runtime.BuiltinFunction) !void {
        function.* = .{ .steps = steps, .data = self };
        try engine.defineBuiltinFunction(realm, "noteRun", 0, function);
    }
};

/// The agent under test runs no script again: a classic script's first
/// statement never runs, and the script gives no value.
fn expectScriptRefused(realm: runtime.Context, notes: *const Notes) !void {
    const before = notes.runs;
    if (evaluate(realm, "noteRun(); 42")) |value| {
        value.release();
        return error.ScriptRanAfterTheLimit;
    } else |_| {}
    try std.testing.expectEqual(before, notes.runs);
}

test "a promise chain that reaches its agent's memory limit kills the agent, never the process, and another agent runs on" {
    try withRunaway(struct {
        fn body(_: *engine.Agent, realm: runtime.Context, heard: *Heard) !void {
            var notes: Notes = .{};
            var note_function: runtime.BuiltinFunction = undefined;
            try notes.define(realm, &note_function);
            // The issue's page: each microtask queues the next, and every
            // promise of the chain stays alive (each resolved with the next).
            // Each keeps 64 KB too, so the limit is about 500 steps away
            // (GitHub #967).
            // The script returns at once; its clean up's checkpoint runs away.
            if (evaluate(realm, "function step() { const next = Promise.resolve().then(step); next.held = new Array(8192).fill(0); return next; } step(); 'started'")) |value| value.release() else |_| {}
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
            try expectScriptRefused(realm, &notes);
            try expectScriptRefused(realm, &notes);
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
        }
    }.body);
}

test "an array that grows without bound in one script kills the agent the same way" {
    try withRunaway(struct {
        fn body(_: *engine.Agent, realm: runtime.Context, heard: *Heard) !void {
            var notes: Notes = .{};
            var note_function: runtime.BuiltinFunction = undefined;
            try notes.define(realm, &note_function);
            // One script, no checkpoint: the loop's own allocations reach
            // the limit.
            if (evaluate(realm, "const keep = []; for (;;) keep.push(new Array(8192).fill(0));")) |value| {
                value.release();
                return error.RunawayScriptReturnedAValue;
            } else |_| {}
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
            try expectScriptRefused(realm, &notes);
        }
    }.body);
}

test "a callback of an agent past its memory limit is not run" {
    try withRunaway(struct {
        fn body(_: *engine.Agent, realm: runtime.Context, heard: *Heard) !void {
            var notes: Notes = .{};
            var note_function: runtime.BuiltinFunction = undefined;
            try notes.define(realm, &note_function);
            // A function made before the limit, called by the host after it,
            // as a timer's or an event listener's callback would be.
            const function = try evaluate(realm, "(function () { noteRun(); return 7; })");
            const callback: engine.CallbackFunction = .{ .function = function, .context = realm };
            defer callback.release();
            if (evaluate(realm, "const keep = []; for (;;) keep.push(new Array(8192).fill(0));")) |value| value.release() else |_| {}
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
            if (engine.invokeCallbackFunction(realm, "", &callback, .undefined, &.{}, .rethrow)) |completion| switch (completion) {
                .normal => |value| {
                    value.release();
                    return error.CallbackRanAfterTheLimit;
                },
                .throw => |thrown| thrown.release(),
            } else |_| {}
            try std.testing.expectEqual(@as(u32, 0), notes.runs);
        }
    }.body);
}

/// `script`, which never ends by itself, in an agent with `memory_limit`: the agent is killed, once, and the process lives.
///
/// What it asks for when it reaches the limit is one piece that no small raise of the limit has room for (GitHub #1231). V8 calls
/// the limit's callback once, collects, tries that allocation once more, and ends the process if it fails again
/// (src/heap/heap-allocator.cc RetryCustomAllocateOrFail, "CALL_AND_RETRY_LAST"): a script is ended at its next interrupt check,
/// so it has to get its piece first.
fn expectKilledBy(comptime script: []const u8) !void {
    try withRunaway(struct {
        fn body(_: *engine.Agent, realm: runtime.Context, heard: *Heard) !void {
            var notes: Notes = .{};
            var note_function: runtime.BuiltinFunction = undefined;
            try notes.define(realm, &note_function);
            if (evaluate(realm, script)) |value| {
                value.release();
                return error.RunawayScriptReturnedAValue;
            } else |_| {}
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
            try expectScriptRefused(realm, &notes);
        }
    }.body);
}

test "an agent whose script asks for arrays of 64 MB is killed at its limit, not the process" {
    try expectKilledBy("const keep = []; for (;;) keep.push(new Array(1 << 24).fill(0));");
}

test "an agent whose one array grows without end is killed at its limit, not the process" {
    // By half of itself each time.
    try expectKilledBy("const keep = []; for (;;) keep.push(0);");
}

test "an agent whose script asks for arrays of 64 MB of doubles is killed at its limit, not the process" {
    try expectKilledBy("const keep = []; for (;;) keep.push(new Array(1 << 23).fill(0.5));");
}

test "an agent whose script asks for texts of 64 MB is killed at its limit, not the process" {
    // (repeat() makes a rope, charCodeAt() one flat text of it.)
    try expectKilledBy("const keep = []; for (;;) { const text = String(10000000 + keep.length).repeat(1 << 23); text.charCodeAt(3); keep.push(text); }");
}

test "an agent whose Map grows without end is killed at its limit, not the process" {
    // By twice its table each time.
    try expectKilledBy("const map = new Map(); for (let i = 0; ; i++) map.set(i, i);");
}

test "an agent whose script asks for one text of a gigabyte is killed at its limit, not the process" {
    // V8's largest object: 2^29 - 24 characters of two bytes each.
    try expectKilledBy("const text = '\\u0100'.repeat((1 << 29) - 24); text.charCodeAt(3); for (;;) ;");
}

/// An agent whose script keeps arrays of `length` elements without end: killed at its limit, once, with a heap that is a small multiple of it.
///
/// V8 raises the limit for the killed agent's last steps by room for one large piece (memory_limit.zig `piece_room`), so a script that is
/// asked to end and does not hear it goes on to the end of the cage, and V8 ends the process there (GitHub #1612): with arrays of 100, 1,000
/// and 4,000 elements, whose loop V8 had compiled without a point where it can be ended (#1613).
fn expectKilledKeeping(comptime length: []const u8) !void {
    try expectKilledKeepingIn(0, length);
}

/// The same in a function that has so many statements before its loop, and has run for a while, so that V8 has given it its budget.
fn expectKilledKeepingIn(comptime statements: usize, comptime length: []const u8) !void {
    try withRunaway(struct {
        fn body(agent: *engine.Agent, realm: runtime.Context, heard: *Heard) !void {
            var notes: Notes = .{};
            var note_function: runtime.BuiltinFunction = undefined;
            try notes.define(realm, &note_function);
            const loop = if (statements == 0) "for (;;) keep.push(new Array(" ++ length ++ ").fill(0));" else "for (let i = 0; i < 1e6; i++); for (;;) keep = [keep, new Array(" ++ length ++ ").fill(0)];";
            var source: std.ArrayList(u8) = .empty;
            defer source.deinit(std.testing.allocator);
            try source.appendSlice(std.testing.allocator, "let keep = []; ");
            if (statements != 0) try source.appendSlice(std.testing.allocator, "function run(other) { ");
            for (0..statements) |_| try source.appendSlice(std.testing.allocator, "if (other) other(1); ");
            try source.appendSlice(std.testing.allocator, if (statements == 0) loop else loop ++ " } run();");
            if (evaluate(realm, source.items)) |value| {
                value.release();
                return error.RunawayScriptReturnedAValue;
            } else |_| {}
            try std.testing.expectEqual(@as(u32, 1), heard.limit_calls.load(.monotonic));
            var limit: usize = 0;
            var used: usize = 0;
            // `keep` is the realm's: what the script kept is there still.
            ffi.v8_Isolate_HeapSizeLimit(@ptrCast(@alignCast(agent)), &limit, &used);
            if (used > 3 * memory_limit) {
                std.debug.print("arrays of " ++ length ++ ": {d} MiB on the heap of an agent whose limit is {d}\n", .{ used / mb, memory_limit / mb });
                return error.TheAgentWentFarPastItsLimit;
            }
            try expectScriptRefused(realm, &notes);
        }
    }.body);
}

test "an agent whose script keeps small arrays without end is killed at its limit, whatever their size" {
    inline for (.{ "8", "100", "1000", "4000", "8192" }) |length| try expectKilledKeeping(length);
}

test "an agent whose script keeps arrays without end is killed at its limit, whatever the size of its function" {
    // Unoptimized code looks for interrupts when its function's budget is used up, and the larger the function, the larger the budget. The
    // script is told to end at the limit, and has used up the heap that it was given to end in before it looks. The second of these is too
    // large for V8 to optimize it.
    try expectKilledKeepingIn(8000, "1000");
    try expectKilledKeepingIn(1500, "8000");
    try expectKilledKeepingIn(3000, "8000");
}

test "the callback of an agent's limit comes on the agent's own thread, whatever V8 compiles beside it" {
    // V8 made the object of a function's compiled code on the thread that compiled it, on the agent's heap, and where that heap was
    // at its limit it called the limit's callback there (src/heap/heap-allocator.cc RetryCustomAllocateLight), inside a handle scope
    // of the agent's, whose own thread opens and closes such scopes meanwhile: the count of the open ones was wrong after that, and
    // the process ended some time later ("Cannot create a handle without a HandleScope", GitHub #1231). One agent in nine, if the
    // loop that reaches the limit is what V8 compiles. The callback checks its thread (memory_limit.zig).
    for (0..40) |_| try expectKilledBy("const keep = []; for (;;) keep.push(new Array(8192).fill(0));");
}
