//! engine.scriptsCutShort (GitHub #1581): the agent says that a callback, or a microtask checkpoint, did not run to its end because of its
//! host - an abort ended it, or it was not begun, the agent being killed. A callback's caller hears of its own (`error.ScriptAborted`,
//! abort1_callback_abort_test.zig); of the promise reactions behind it nobody does: the engine drops the rest of a checkpoint that an abort
//! ends. What script ends by itself, a throw among it, does not count.
//!
//! The aborts are asked from inside the script that they end, as there: by a function of the host's, then a loop.
const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");

const no_hooks: protocol.HostHooks = .{};

const WindowHost = struct {
    fn createGlobalObject(realm: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, realm) catch null;
    }
};

/// The host's functions that the page calls, BORROWED by its realm until it ends.
const Page = struct {
    agent: *protocol.Agent = undefined,
    realm: runtime.Context = undefined,
    abort: runtime.BuiltinFunction = undefined,
    interrupt: runtime.BuiltinFunction = undefined,
    kill: runtime.BuiltinFunction = undefined,
    note: runtime.BuiltinFunction = undefined,
    /// How often script called `note()`.
    notes: usize = 0,

    fn open(self: *Page) !void {
        test_process.start();
        self.agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(self.agent);
        self.realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = self.agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        errdefer protocol.destroyWindowRealm(self.realm, .global_detached);
        self.abort = .{ .steps = abortSteps, .data = self };
        self.interrupt = .{ .steps = interruptSteps, .data = self };
        self.kill = .{ .steps = killSteps, .data = self };
        self.note = .{ .steps = noteSteps, .data = self };
        inline for (.{ "abort", "interrupt", "kill", "note" }) |name| try protocol.defineBuiltinFunction(self.realm, name, 0, &@field(self, name));
    }

    fn close(self: *Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn of(data: ?*anyopaque) *Page {
        return @ptrCast(@alignCast(data.?));
    }

    fn abortSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        protocol.abortRunningScript(of(data).agent);
        return .undefined;
    }

    fn interruptSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        protocol.requestInterrupt(of(data).agent, interrupted, null);
        return .undefined;
    }

    fn interrupted(agent: *protocol.Agent, _: ?*anyopaque) callconv(.c) void {
        protocol.abortInterruptedScript(agent);
    }

    fn killSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        protocol.killAgent(of(data).agent);
        return .undefined;
    }

    fn noteSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        of(data).notes += 1;
        return .undefined;
    }

    fn ignoreReport(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}

    fn value(self: *const Page, source: []const u8) !protocol.Owned {
        return protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "https://example.test/", null, .{ .report = ignoreReport });
    }

    /// How the call of `callback`, a function or an object with a handleEvent, ended, and whether the agent said that something of it was
    /// cut short. The abort is over then.
    fn call(self: *const Page, callback: protocol.Owned) !struct { aborted: bool, cut: bool } {
        const before = protocol.scriptsCutShort(self.agent);
        const operation: protocol.CallbackInterface = .{ .object = callback, .context = self.realm };
        var aborted = false;
        if (protocol.callUserObjectOperation(self.realm, "", &operation, "handleEvent", .undefined, &.{}, .{ .report = .{ .report = ignoreReport } })) |completion| {
            switch (completion) {
                inline else => |owned| owned.release(),
            }
        } else |err| {
            try testing.expectEqual(error.ScriptAborted, err);
            aborted = true;
        }
        const cut = protocol.scriptsCutShort(self.agent) != before;
        protocol.resumeScripts(self.agent);
        return .{ .aborted = aborted, .cut = cut };
    }

    /// The callback `source` ended as `aborted` says, and `cut` is what the agent says of it and of the reactions behind it.
    fn expectCall(self: *const Page, source: []const u8, aborted: bool, cut: bool) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const callback = try self.value(source);
        defer callback.release();
        const ended = try self.call(callback);
        try testing.expectEqual(aborted, ended.aborted);
        try testing.expectEqual(cut, ended.cut);
    }
};

test "scriptsCutShort tells of a callback that the host's abort ends, and of the microtasks behind one" {
    var page: Page = .{};
    try page.open();
    defer page.close();
    inline for (.{ "abort", "interrupt" }) |way| {
        const stops = way ++ "(); for (;;) {}";
        try page.expectCall("(() => { " ++ stops ++ " })", true, true);
        try page.expectCall("({ handleEvent() { " ++ stops ++ " } })", true, true);
        try page.expectCall("({ get handleEvent() { " ++ stops ++ " } })", true, true);
        // The callback was over: its caller is told of nothing else.
        try page.expectCall("(() => { Promise.resolve().then(() => { " ++ stops ++ " }); })", false, true);
        try page.expectCall("(async () => { await 0; " ++ stops ++ " })", false, true);
        // And another one runs to its end after it.
        try page.expectCall("(async () => { await 0; note(); })", false, false);
    }
    try testing.expectEqual(@as(usize, 2), page.notes);
}

test "scriptsCutShort does not count what script ends by itself" {
    var page: Page = .{};
    try page.open();
    defer page.close();
    for ([_][]const u8{
        "(() => 1)",
        "(() => { throw new Error('its own'); })",
        "({ handleEvent: 1 })",
        "({ get handleEvent() { throw new Error('its own'); } })",
        "(() => { Promise.resolve().then(() => { throw new Error('its own'); }); })",
        "(async () => { await 0; throw new Error('its own'); })",
        "(() => { const deeper = () => deeper(); deeper(); })",
    }) |source| try page.expectCall(source, false, false);
}

test "scriptsCutShort tells of what a killed agent does not begin: the microtasks behind a callback, and the next callback" {
    if (comptime protocol.capabilities.agent_kill == .unsupported) return error.SkipZigTest;
    var page: Page = .{};
    try page.open();
    defer page.close();
    const last = try page.value("(() => { Promise.resolve().then(note); kill(); })");
    defer last.release();
    const next = try page.value("(() => { note(); })");
    defer next.release();
    // The kill comes at its last check: it may come to its end, and its reaction does not begin.
    try testing.expect((try page.call(last)).cut);
    const refused = try page.call(next);
    try testing.expect(refused.aborted and refused.cut);
    try testing.expectEqual(@as(usize, 0), page.notes);
}
