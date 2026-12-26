//! engine.killAgent (GitHub #1587) that meets a callback which native code calls from a microtask, as a stream calls its source. The kill ends that call. The
//! native code goes on, and V8 has forgotten the end that was asked for: it asks for one end of what runs, and the next call of native code that prepares for
//! script clears it. Nor is it enough to ask once more there, as another call of the same native code may meet that request in one of V8's builtins and clear it
//! too. The rest of the checkpoint does not run on either, though it is script that queues itself for ever: a killed agent is asked for its end again and again
//! until it has ended (protocol_agents.zig `killAgent`).
//!
//! The kill is asked for inside the callback, by a function of the host's, and what runs on counts itself and ends after a while.
const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const protocol = @import("engine");
const interfaces = @import("interfaces");

const no_hooks: protocol.HostHooks = .{};

fn createGlobalObject(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

/// As many turns as script that nobody ends makes: seconds of them. (An end comes at one of V8's own checks, which a loop makes now and then.)
const enough = 1_000_000;

/// The host's functions that the page calls, BORROWED by its realm until it ends.
const Page = struct {
    agent: *protocol.Agent = undefined,
    realm: runtime.Context = undefined,
    kill: runtime.BuiltinFunction = undefined,
    tick: runtime.BuiltinFunction = undefined,
    queue: runtime.BuiltinFunction = undefined,
    now: runtime.BuiltinFunction = undefined,
    callback: ?protocol.Owned = null,
    turns: usize = 0,
    /// The turns after which its script ends by itself.
    most: usize = enough,
    /// The host's microtasks that called the callback, and those whose call was ended or refused.
    called: usize = 0,
    ended: usize = 0,
    /// Its Browser's, so that no other thread's page has a part in it.
    scope: runtime.BrowserScope = undefined,

    fn open(self: *Page) !void {
        test_process.start();
        self.scope = .init(std.heap.c_allocator);
        errdefer self.scope.deinit();
        self.agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(self.agent);
        self.realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = self.agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .browser_scope = &self.scope,
            .create_global_object = createGlobalObject,
        });
        errdefer protocol.destroyWindowRealm(self.realm, .global_detached);
        self.kill = .{ .steps = killSteps, .data = self };
        self.tick = .{ .steps = tickSteps, .data = self };
        self.queue = .{ .steps = queueSteps, .data = self };
        self.now = .{ .steps = nowSteps, .data = self };
        inline for (.{ "kill", "tick", "queue", "now" }) |name| try protocol.defineBuiltinFunction(self.realm, name, 0, &@field(self, name));
    }

    fn close(self: *Page) void {
        if (self.callback) |callback| callback.release();
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
        self.scope.deinit();
    }

    fn of(data: ?*anyopaque) *Page {
        return @ptrCast(@alignCast(data.?));
    }

    fn killSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        protocol.killAgent(of(data).agent);
        return .undefined;
    }

    /// Whether the script that asks goes on.
    fn tickSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        of(data).turns += 1;
        return runtime.JSValue.fromBoolean(of(data).turns < of(data).most);
    }

    fn queueSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        protocol.queueRealmMicrotask(of(data).realm, &.{ .fulfilled = call, .dropped = dropped }, data) catch return error.OutOfMemory;
        return .undefined;
    }

    /// The callback is called here, in the script's own microtask.
    fn nowSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        call(data, .undefined);
        return .undefined;
    }

    fn call(data: ?*anyopaque, _: runtime.JSValue) void {
        const self = of(data);
        self.called += 1;
        const operation: protocol.CallbackInterface = .{ .object = self.callback.?, .context = self.realm };
        if (protocol.callUserObjectOperation(self.realm, "", &operation, "handleEvent", .undefined, &.{}, .{ .report = .{ .report = ignoreReport } })) |completion| {
            switch (completion) {
                inline else => |owned| owned.release(),
            }
        } else |_| self.ended += 1;
        // What a stream does next: a promise of its own settles, and it waits for one, for which V8 runs a builtin.
        var promise = protocol.createPromise(self.realm) catch return;
        defer protocol.releasePromiseCapability(&promise);
        if (promise.promiseValue()) |value| protocol.reactToPromise(self.realm, value, &.{ .fulfilled = settled, .rejected = settled, .dropped = dropped }, self) catch {};
        protocol.resolvePromise(&promise, .undefined) catch {};
    }

    fn settled(_: ?*anyopaque, _: runtime.JSValue) void {}

    fn dropped(_: ?*anyopaque) void {}

    fn ignoreReport(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}

    fn run(self: *const Page, source: []const u8) !protocol.Owned {
        return protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "https://example.test/", null, .{ .report = ignoreReport });
    }

    /// How often the agent was asked for its end again.
    fn askedAgain(self: *const Page) !u32 {
        return (v8.protocol_agents.callbackRecordOf(@ptrCast(@alignCast(self.agent))) orelse return error.NoRecord).asked_again_for_test;
    }

    /// `script` is evaluated, and the checkpoint at its end has the microtasks that it queued: how many turns it made in all.
    fn turnsOf(self: *Page, callback: []const u8, script: []const u8) !usize {
        self.callback = try self.run(callback);
        if (self.run(script)) |value| value.release() else |_| {}
        // What a checkpoint of the event loop's would still find.
        protocol.performMicrotaskCheckpoint(self.agent) catch {};
        return self.turns;
    }
};

/// Two chains of microtasks that nothing but the agent's end ends.
const chains = "(async () => { await null; while (tick()) await null; })(); (async () => { await null; while (tick()) await null; })();";

test "bst598 kill: a checkpoint ends though the kill meets a callback that native code calls from one of its microtasks" {
    if (comptime protocol.capabilities.agent_kill == .unsupported) return error.SkipZigTest;
    // One of the host's microtasks before the script's; a run of three; and a method that script calls in a microtask of its own, as a stream's iterator is
    // called, once and again and again.
    inline for (.{ "queue(); ", "queue(); queue(); queue(); ", "(async () => { await null; now(); })(); ", "(async () => { await null; while (tick()) now(); })(); " }) |begin| {
        errdefer std.debug.print("{s}\n", .{begin});
        var page: Page = .{};
        try page.open();
        defer page.close();
        const turns = try page.turnsOf("(() => { kill(); for (;;) {} })", begin ++ chains);
        // (The others of a run may go with the first.)
        try testing.expect(page.called > 0 and page.called == page.ended);
        if (turns >= enough) return error.RanOnToItsOwnEnd;
    }
}

test "bst598 kill: the same checkpoint runs to its end in an agent that nobody kills" {
    var page: Page = .{ .most = 10_000 };
    try page.open();
    defer page.close();
    try testing.expectEqual(@as(usize, 10_000), try page.turnsOf("(() => 1)", "queue(); (async () => { while (tick()) await null; })();"));
    try testing.expectEqual(@as(usize, 1), page.called);
    try testing.expectEqual(@as(usize, 0), page.ended);
}

test "bst598 kill: an agent whose script ends with the kill is not asked for its end again" {
    if (comptime protocol.capabilities.agent_kill == .unsupported) return error.SkipZigTest;
    for ([_][]const u8{ "kill(); for (;;) {}", "(async () => { await null; kill(); for (;;) await null; })();", "kill();" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        var page: Page = .{};
        try page.open();
        defer page.close();
        if (page.run(script)) |value| value.release() else |_| {}
        try testing.expectEqual(@as(u32, 0), try page.askedAgain());
    }
}

/// Agents that are over when the next request for each of them is due, one after the other, so that one may have its isolate where another's was.
const Short = struct {
    failure: ?anyerror = null,

    fn run(self: *Short) void {
        for (0..250) |_| one() catch |err| {
            self.failure = err;
            return;
        };
    }

    fn one() !void {
        var page: Page = .{};
        try page.open();
        defer page.close();
        page.callback = try page.run("(() => { kill(); for (;;) {} })");
        if (page.run("now(); for (;;) {}")) |value| {
            value.release();
            return error.NotEnded;
        } else |_| {}
        // The end that native code met was not the last, so one is due.
        if (try page.askedAgain() == 0) return error.NothingIsDue;
    }
};

test "bst598 kill: a thousand agents are gone when V8's threads are to ask for the end of each, and so is the process at last" {
    if (comptime protocol.capabilities.agent_kill == .unsupported) return error.SkipZigTest;
    // (The process starts once, not on each thread at a time.)
    test_process.start();
    var short: [4]Short = @splat(.{});
    var threads: [short.len]std.Thread = undefined;
    for (&short, &threads) |*one, *thread| thread.* = try std.Thread.spawn(.{}, Short.run, .{one});
    for (threads) |thread| thread.join();
    for (short) |one| if (one.failure) |err| return err;
}
