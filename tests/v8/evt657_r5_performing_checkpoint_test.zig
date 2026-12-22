//! engine.performingMicrotaskCheckpoint (lane evt657 round 5, GitHub #665,
//! #778): true while a microtask of any of the agent's queues runs - its own
//! queue or a window agent's, a promise job or steps of the host's - and
//! false in a script, in a task and once the checkpoint is over, also one an
//! abort ended. What reads it: a timer's nesting level
//! (tests/html/evt657_r5_timer_test.zig).

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn run(realm: runtime.Context, source: []const u8) void {
    if (engine.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, .{ .report = ignore })) |value| value.release() else |_| {}
}

/// What the operation answered at each `ask()` and each step of the host's,
/// as one letter each: "y" for true, "n" for false.
const Answers = struct {
    agent: *engine.Agent,
    seen: [32]u8 = undefined,
    count: usize = 0,

    fn note(self: *Answers) void {
        self.seen[self.count] = if (engine.performingMicrotaskCheckpoint(self.agent)) 'y' else 'n';
        self.count += 1;
    }

    fn expect(self: *Answers, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, self.seen[0..self.count]);
        self.count = 0;
    }

    fn ask(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Answers = @ptrCast(@alignCast(data.?));
        self.note();
        return .undefined;
    }

    /// Asks, then aborts the agent's script.
    fn askAndAbort(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Answers = @ptrCast(@alignCast(data.?));
        self.note();
        engine.abortRunningScript(self.agent);
        return .undefined;
    }

    fn steps(data: ?*anyopaque) void {
        const self: *Answers = @ptrCast(@alignCast(data.?));
        self.note();
    }
};

fn check() !void {
    test_process.start();
    const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
    defer own_runtime.end();
    interfaces.process_hooks.startHooksForTest();
    const hooks: engine.HostHooks = .{};
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    var answers: Answers = .{ .agent = agent };
    var ask: runtime.BuiltinFunction = .{ .steps = Answers.ask, .data = &answers };
    var ask_and_abort: runtime.BuiltinFunction = .{ .steps = Answers.askAndAbort, .data = &answers };
    // A realm of the agent's own queue (key 0), then one whose window agent
    // has a queue of its own.
    for ([_]u64{ 0, 1 }) |key| {
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = testing.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = if (key == 0) null else "https://a.evt657.test",
            .parent = null,
            .create_global_object = createGlobal,
            .agent_cluster = key,
        });
        defer engine.destroyWindowRealm(realm, .global_detached);
        try engine.defineBuiltinFunction(realm, "ask", 0, &ask);
        try engine.defineBuiltinFunction(realm, "askAndAbort", 0, &ask_and_abort);

        answers.note();
        try answers.expect("n");
        // In a script; in a function's microtask, a promise job and an async
        // function's rest of its checkpoint; after it.
        run(realm, "ask(); queueMicrotask(() => { ask(); queueMicrotask(ask); }); Promise.resolve().then(() => ask()); (async () => { ask(); await null; ask(); })();");
        answers.note();
        // Not in order: which queue drains when is not asked here. The two
        // of the script are first, the note after it last.
        try answers.expect("nnyyyyn");
        // Steps of the host's, at the event loop's own checkpoint.
        try engine.queueAgentMicrotask(realm, Answers.steps, &answers);
        try answers.expect("");
        try engine.performMicrotaskCheckpoint(agent);
        answers.note();
        try answers.expect("yn");
        // A checkpoint an abort ended is over.
        run(realm, "queueMicrotask(() => { askAndAbort(); for (;;) {} }); queueMicrotask(ask);");
        engine.resumeScripts(agent);
        answers.note();
        try answers.expect("yn");
        run(realm, "ask()");
        try answers.expect("n");
    }
}

fn thread(result: *anyerror!void) void {
    result.* = check();
}

test "evt657 r5: a microtask checkpoint is being performed in a microtask of any queue and nowhere else" {
    // A thread of its own: tests/v8 is one process (mtq1's withRealms).
    var result: anyerror!void = {};
    const own = try std.Thread.spawn(.{}, thread, .{&result});
    own.join();
    try result;
}
