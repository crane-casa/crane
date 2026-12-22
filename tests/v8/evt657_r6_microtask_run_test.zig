//! A run of host microtasks is one microtask of V8's (lane evt657 round 6,
//! GitHub #658; [ruling evt657-40]). The engine keeps the host's microtasks -
//! queueMicrotask()'s functions, a mutation observer's delivery, the host's
//! own steps - in lists of its own, one for each of V8's queues, and V8 holds
//! one microtask for as many of them as were queued one after another. A
//! promise job queued in between ends the run, so that every microtask of a
//! queue still runs first in, first out. V8's queue runs a CallbackTask at
//! some 800 instructions each, a fifth of queueMicrotask()'s cost.
//!
//! What must hold, each a test:
//! - runs form: consecutive host microtasks are one of V8's, whatever kinds
//!   they are, and anything V8 queues between two ends the run - in the
//!   agent's own queue and in a window agent's;
//! - an exception in one is its own, and the rest of the run goes on;
//! - V8's continuation-preserved data is each microtask's own;
//! - an abort inside one leaves the rest as an abort leaves a queue: the
//!   agent's steps queued again by an interrupt's, the functions let go, a
//!   realm's steps dropped once;
//! - a realm that ends in the middle of a run ends its own microtasks alone;
//! - a microtask queued as a checkpoint ends starts a run of its own.
//!
//! The order of everything, against a plain queue over random mixes of every
//! kind: tests/html/evt657_r6_microtask_order_test.zig.
//!
//! tests/v8/evt657_r5_function_microtask_test.zig, realm_microtask_test.zig,
//! microtask_dropped_end_test.zig and mtq1_window_agent_queues_test.zig pin
//! the kinds one by one.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// The microtasks made in V8 for the host's so far (a Debug count).
fn runs(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.host_microtask_runs;
}

/// `source` in `realm` answers "ok", and it and its checkpoint made `more`
/// microtasks in V8 for the host's.
fn expectRuns(page: *fixture.Page, realm: runtime.Context, source: []const u8, more: u64) !void {
    const before = try runs(page);
    try fixture.ok(realm, source);
    if (comptime builtin.mode != .debug) return;
    testing.expectEqual(before + more, try runs(page)) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

// ============================================================================
// The runs, and their ends
// ============================================================================

/// The microtasks of the tests below, native or not, as they ran: each has a
/// number, and `note(n)` appends it.
const Host = struct {
    page: *fixture.Page,
    order: [64]u8 = undefined,
    len: usize = 0,
    steps: [64]Step = undefined,
    child: ?runtime.Context = null,
    functions: [names.len]runtime.BuiltinFunction = undefined,

    const names = [_][]const u8{ "note", "agentStep", "realmStep", "throwingStep", "abortAgent", "interruptAgent", "endChild", "setData", "noteData" };

    const Step = struct {
        host: *Host,
        number: u8,
        dropped: u32 = 0,

        /// Notes the step, or 100 more than its number where the microtask
        /// before it left it an exception.
        fn run(data: ?*anyopaque) void {
            const self: *Step = @ptrCast(@alignCast(data.?));
            const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.host.page.agent));
            self.host.note(self.number + @as(u8, if (ffi.v8_Debug_HasPendingException(isolate)) 100 else 0));
        }

        fn fulfilled(data: ?*anyopaque, _: runtime.JSValue) void {
            run(data);
        }

        fn drop(data: ?*anyopaque) void {
            const self: *Step = @ptrCast(@alignCast(data.?));
            self.dropped += 1;
        }

        /// Native steps that leave an exception behind them, as a host
        /// function that calls V8 with no TryCatch does.
        fn throwAndLeave(data: ?*anyopaque) void {
            const self: *Step = @ptrCast(@alignCast(data.?));
            self.host.note(self.number);
            const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.host.page.agent));
            const value = ffi.v8_Undefined(isolate) orelse return;
            defer ffi.v8_Global_Dispose(value);
            ffi.v8_Isolate_ThrowException(isolate, value);
        }

        const realm_steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .dropped = drop };
    };

    fn note(self: *Host, number: u8) void {
        if (self.len < self.order.len) self.order[self.len] = number;
        self.len += 1;
    }

    fn call(self: *Host, comptime name: []const u8, args: []const runtime.JSValue) !void {
        const number: u8 = if (args.len == 0) 0 else @intFromFloat(args[0].asNumber() orelse 0);
        const step = &self.steps[number];
        const eql = std.mem.eql;
        if (comptime eql(u8, name, "note")) {
            self.note(number);
        } else if (comptime eql(u8, name, "agentStep")) {
            try engine.queueAgentMicrotask(self.page.realm, Step.run, step);
        } else if (comptime eql(u8, name, "realmStep")) {
            try engine.queueRealmMicrotask(self.child orelse self.page.realm, &Step.realm_steps, step);
        } else if (comptime eql(u8, name, "throwingStep")) {
            try engine.queueAgentMicrotask(self.page.realm, Step.throwAndLeave, step);
        } else if (comptime eql(u8, name, "abortAgent")) {
            engine.abortRunningScript(self.page.agent);
        } else if (comptime eql(u8, name, "interruptAgent")) {
            engine.requestInterrupt(self.page.agent, onInterrupt, null);
        } else if (comptime eql(u8, name, "endChild")) {
            engine.destroyWindowRealm(self.child.?, .global_detached);
            self.child = null;
        } else if (comptime eql(u8, name, "setData")) {
            const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.page.agent));
            if (number == 0) return ffi.v8_Debug_SetContinuationData(isolate, null);
            const value: *ffi.Value = @ptrCast(ffi.v8_Integer_New(isolate, number));
            defer ffi.v8_Global_Dispose(value);
            ffi.v8_Debug_SetContinuationData(isolate, value);
        } else if (comptime eql(u8, name, "noteData")) {
            // The number set, and 0 for undefined.
            const isolate: *ffi.Isolate = @ptrCast(@alignCast(self.page.agent));
            const value = ffi.v8_Debug_ContinuationData(isolate) orelse return error.NoValue;
            defer ffi.v8_Global_Dispose(value);
            const context = self.page.realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
            self.note(if (ffi.v8_Value_IsUndefined(value)) 0 else @intCast(ffi.v8_Value_Int32Value(value, context)));
        }
    }

    fn onInterrupt(agent: *engine.Agent, _: ?*anyopaque) callconv(.c) void {
        engine.abortInterruptedScript(agent);
    }

    /// The functions above as `realm`'s globals of those names.
    fn define(self: *Host, realm: runtime.Context) !void {
        for (&self.steps, 0..) |*step, i| step.* = .{ .host = self, .number = @intCast(i) };
        inline for (names, 0..) |name, i| {
            self.functions[i] = .{ .data = self, .steps = struct {
                fn steps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
                    const host: *Host = @ptrCast(@alignCast(data.?));
                    host.call(name, args) catch return error.OperationFailed;
                    return .undefined;
                }
            }.steps };
            try engine.defineBuiltinFunction(realm, name, 1, &self.functions[i]);
        }
    }

    /// What ran since the last look, in order.
    fn expect(self: *Host, expected: []const u8) !void {
        try testing.expectEqualSlices(u8, expected, self.order[0..@min(self.len, self.order.len)]);
        self.len = 0;
    }
};

test "evt657 r6: host microtasks queued one after another are one microtask of V8's, whatever they are; what V8 queues in between ends the run" {
    for ([_]u64{ 0, 657 }) |cluster| {
        var page = try fixture.Page.makeWith(.{ .agent_cluster = cluster });
        defer page.end();
        var host: Host = .{ .page = &page };
        try host.define(page.realm);
        const realm = page.realm;

        try expectRuns(&page, realm, "for (let i = 1; i <= 5; i++) queueMicrotask(() => note(i)); 'ok'", 1);
        try host.expect(&.{ 1, 2, 3, 4, 5 });
        // Every kind the host queues, whoever's it is.
        try expectRuns(&page, realm, "queueMicrotask(() => note(1)); queueMicrotask(note.bind(null, 2)); agentStep(3); realmStep(4); queueMicrotask(() => note(5)); 'ok'", 1);
        try host.expect(&.{ 1, 2, 3, 4, 5 });
        // A promise job, an await's and a thenable's.
        try expectRuns(&page, realm, "queueMicrotask(() => note(1)); Promise.resolve().then(() => note(2)); queueMicrotask(() => note(3)); queueMicrotask(() => note(4)); 'ok'", 2);
        try host.expect(&.{ 1, 2, 3, 4 });
        try expectRuns(&page, realm, "queueMicrotask(() => note(1)); (async () => { await null; note(2); })(); queueMicrotask(() => note(3)); 'ok'", 2);
        try host.expect(&.{ 1, 2, 3 });
        try expectRuns(&page, realm, "queueMicrotask(() => note(1)); Promise.resolve({ then(settle) { note(2); settle(); } }).then(() => note(4)); queueMicrotask(() => note(3)); 'ok'", 2);
        try host.expect(&.{ 1, 2, 3, 4 });
        // One queued by the run's own last microtask: still the same run, as
        // nothing waits in V8's queue - unless that one queued a job first,
        // while V8 counts it neither as waiting nor as finished.
        try expectRuns(&page, realm, "queueMicrotask(() => { note(1); queueMicrotask(() => { note(2); queueMicrotask(() => note(3)); }); }); 'ok'", 1);
        try host.expect(&.{ 1, 2, 3 });
        try expectRuns(&page, realm, "queueMicrotask(() => { Promise.resolve().then(() => note(1)); queueMicrotask(() => note(2)); }); 'ok'", 2);
        try host.expect(&.{ 1, 2 });
        // Queued by a promise job: after what that job queued before it.
        try expectRuns(&page, realm, "Promise.resolve().then(() => { queueMicrotask(() => note(1)); Promise.resolve().then(() => note(2)); queueMicrotask(() => note(3)); }); 'ok'", 2);
        try host.expect(&.{ 1, 2, 3 });
        // Each checkpoint starts anew.
        try expectRuns(&page, realm, "queueMicrotask(() => note(1)); 'ok'", 1);
        try expectRuns(&page, realm, "queueMicrotask(() => note(2)); 'ok'", 1);
        try host.expect(&.{ 1, 2 });
    }
}

test "evt657 r6: each window agent's queue has runs of its own, whatever is queued in another's between" {
    var page = try fixture.Page.makeWith(.{ .agent_cluster = 1 });
    defer page.end();
    const other = try page.realmWith(.{ .agent_cluster = 2 });
    defer engine.destroyWindowRealm(other, .global_detached);
    var host: Host = .{ .page = &page };
    try host.define(page.realm);
    var others: Host = .{ .page = &page };
    try others.define(other);
    const before = try runs(&page);
    {
        // One script around them all: no checkpoint until its clean up.
        const scope = try engine.prepareToRunScript(page.realm);
        defer engine.cleanUpAfterRunningScript(scope);
        try fixture.ok(page.realm, "queueMicrotask(() => note(1)); 'ok'");
        try fixture.ok(other, "queueMicrotask(() => note(11)); 'ok'");
        try fixture.ok(page.realm, "queueMicrotask(() => note(2)); 'ok'");
        try fixture.ok(other, "Promise.resolve().then(() => note(12)); queueMicrotask(() => note(13)); 'ok'");
        try fixture.ok(page.realm, "queueMicrotask(() => note(3)); 'ok'");
    }
    // The page's clean up runs its own window agent's.
    try host.expect(&.{ 1, 2, 3 });
    try others.expect(&.{});
    try engine.performMicrotaskCheckpoint(page.agent);
    try others.expect(&.{ 11, 12, 13 });
    if (comptime builtin.mode == .debug) try testing.expectEqual(before + 3, try runs(&page));
}

test "evt657 r6: a microtask's exception is its own: reported before the next of its run, which runs with none pending" {
    var page = try fixture.Page.make();
    defer page.end();
    var host: Host = .{ .page = &page };
    try host.define(page.realm);
    try expectRuns(&page, page.realm,
        \\addEventListener('error', (event) => { note(event.error); event.preventDefault(); });
        \\queueMicrotask(() => { throw 1; });
        \\queueMicrotask(() => note(2));
        \\queueMicrotask((() => { throw 3; }).bind(null));
        \\// Native steps that leave an exception to nobody; a native one after them would find it.
        \\throwingStep(4);
        \\queueMicrotask(() => { try { note(5); } catch { note(50); } });
        \\throwingStep(6);
        \\agentStep(7);
        \\throwingStep(8);
        \\realmStep(9);
        \\queueMicrotask(() => { throw 10; });
        \\'ok'
    , 1);
    try host.expect(&.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 });
    // And after the checkpoint.
    try fixture.expect(page.realm, "note(1); String(6 * 7)", "42");
    try host.expect(&.{1});
}

test "evt657 r6: each microtask has the continuation-preserved data it was queued with, whatever the one before it left" {
    var page = try fixture.Page.make();
    defer page.end();
    var host: Host = .{ .page = &page };
    try host.define(page.realm);
    // The first two have data of their own, so each is a run of its own; the
    // rest have none and are one, though its first leaves some behind.
    try expectRuns(&page, page.realm,
        \\setData(1); queueMicrotask(() => noteData());
        \\setData(2); queueMicrotask(() => noteData());
        \\setData(0); queueMicrotask(() => { noteData(); setData(9); });
        \\queueMicrotask(() => noteData());
        \\agentStep(3);
        \\queueMicrotask(() => { noteData(); setData(4); queueMicrotask(() => noteData()); });
        \\queueMicrotask(() => noteData());
        \\'ok'
    , 4);
    try host.expect(&.{ 1, 2, 0, 0, 3, 0, 0, 4 });
}

/// Native steps with no handle scope of their own, 100 handles a time: the
/// most that were ever open after them.
const Untidy = struct {
    isolate: *ffi.Isolate,
    ran: usize = 0,
    first: c_int = 0,
    most: c_int = 0,

    fn run(data: ?*anyopaque) void {
        const self: *Untidy = @ptrCast(@alignCast(data.?));
        const open = ffi.v8_Debug_LeaveHandles(self.isolate, 100);
        if (self.ran == 0) self.first = open;
        self.most = @max(self.most, open);
        self.ran += 1;
    }
};

test "evt657 r6: the handles of one microtask of a run go before the next" {
    var page = try fixture.Page.make();
    defer page.end();
    var untidy: Untidy = .{ .isolate = @ptrCast(@alignCast(page.agent)) };
    const before = try runs(&page);
    for (0..200) |_| try engine.queueAgentMicrotask(page.realm, Untidy.run, &untidy);
    try engine.performMicrotaskCheckpoint(page.agent);
    try testing.expectEqual(@as(usize, 200), untidy.ran);
    if (comptime builtin.mode == .debug) try testing.expectEqual(before + 1, try runs(&page));
    // The first one's stay open as long as the run: it ran in the scope V8
    // opens for its own microtask. No other's do.
    try testing.expect(untidy.most <= untidy.first + 100);
}

/// The microtasks an abort finds after the one it ends: the agent's own
/// steps, a realm's, a function, the agent's own again - one run.
const aborted_run =
    \\globalThis.weak = null;
    \\queueMicrotask(() => note(1));
    \\queueMicrotask(() => { note(2); stop(); for (;;) {} });
    \\agentStep(3);
    \\realmStep(4);
    \\{ let never = () => note(5); weak = new WeakRef(never); queueMicrotask(never); never = null; }
    \\agentStep(6);
;

test "evt657 r6: an interrupt's abort in the middle of a run: the agent's steps after it wait again in their order, the functions and the realm's end" {
    for ([_]u64{ 0, 657 }) |cluster| {
        var page = try fixture.Page.makeWith(.{ .agent_cluster = cluster });
        defer page.end();
        var host: Host = .{ .page = &page };
        try host.define(page.realm);
        try fixture.ok(page.realm, "globalThis.stop = interruptAgent; 'ok'");
        const before = try runs(&page);
        if (engine.evaluateClassicScript(page.realm, .{ .utf8 = aborted_run }, "", null, .{ .report = ignore })) |value| value.release() else |_| {}
        try host.expect(&.{ 1, 2 });
        try testing.expectEqual(@as(u32, 1), host.steps[4].dropped);
        // The interrupt's abort is over with its checkpoint. What waits
        // again runs before what is queued now.
        try fixture.ok(page.realm, "queueMicrotask(() => note(7)); 'ok'");
        try host.expect(&.{ 3, 6, 7 });
        // The run it was in, and one for what waited again with what came after.
        if (comptime builtin.mode == .debug) try testing.expectEqual(before + 2, try runs(&page));
        ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(page.agent)));
        ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(page.agent)));
        try fixture.expect(page.realm, "String(weak.deref())", "undefined");
        try testing.expectEqual(@as(u32, 1), host.steps[4].dropped);
    }
}

test "evt657 r6: a script's abort in the middle of a run: nothing after it runs, the realm's steps are dropped with the realm, and the next run runs" {
    var page = try fixture.Page.make();
    var ended = false;
    defer if (!ended) page.end();
    var host: Host = .{ .page = &page };
    try host.define(page.realm);
    try fixture.ok(page.realm, "globalThis.stop = abortAgent; 'ok'");
    if (engine.evaluateClassicScript(page.realm, .{ .utf8 = aborted_run }, "", null, .{ .report = ignore })) |value| value.release() else |_| {}
    engine.resumeScripts(page.agent);
    try host.expect(&.{ 1, 2 });
    try expectRuns(&page, page.realm, "queueMicrotask(() => { note(7); queueMicrotask(() => note(8)); }); agentStep(9); 'ok'", 1);
    try host.expect(&.{ 7, 9, 8 });
    ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(page.agent)));
    ffi.v8_Isolate_RequestGarbageCollection(@ptrCast(@alignCast(page.agent)));
    try fixture.expect(page.realm, "String(weak.deref())", "undefined");
    try testing.expectEqual(@as(u32, 0), host.steps[4].dropped);
    ended = true;
    page.end();
    try testing.expectEqual(@as(u32, 1), host.steps[4].dropped);
}

test "evt657 r6: a realm that ends in the middle of a run ends its own microtasks, and the rest run" {
    var page = try fixture.Page.make();
    defer page.end();
    const child = try page.childRealm();
    var host: Host = .{ .page = &page, .child = child };
    defer if (host.child) |left| engine.destroyWindowRealm(left, .global_detached);
    try host.define(page.realm);
    try fixture.ok(child, "globalThis.late = () => { throw new Error('a function of a realm that ended'); }; globalThis.queue = queueMicrotask; 'ok'");
    for ([_][]const u8{ "late", "queue" }) |name| {
        const held = try fixture.global(child, name);
        defer ffi.v8_Global_Dispose(held);
        try fixture.setGlobal(page.realm, name, held);
    }
    try fixture.ok(page.realm,
        \\queueMicrotask(() => note(1));
        \\queueMicrotask(() => { note(2); endChild(); });
        \\queue(late);
        \\realmStep(3);
        \\queueMicrotask(() => note(4));
        \\queue(late);
        \\agentStep(5);
        \\queueMicrotask(() => note(6));
        \\'ok'
    );
    try host.expect(&.{ 1, 2, 4, 5, 6 });
    try testing.expectEqual(@as(u32, 1), host.steps[3].dropped);
}

/// Queues `globalThis.late` of `realm` at the end of the next checkpoint: in
/// HTML "perform a microtask checkpoint" step 5 and on, where a promise's
/// `unhandledrejection` listener runs.
const AtCheckpointEnd = struct {
    realm: ?runtime.Context = null,
    failed: ?anyerror = null,

    const hooks: engine.HostHooks = .{ .afterMicrotaskCheckpoint = after };

    fn after(data: ?*anyopaque, _: *engine.Agent) void {
        const self: *AtCheckpointEnd = @ptrCast(@alignCast(data.?));
        const realm = self.realm orelse return;
        self.realm = null;
        queueLate(realm) catch |err| {
            self.failed = err;
        };
    }

    fn queueLate(realm: runtime.Context) !void {
        const record = realm.getRealm() orelse return error.NoRealm;
        const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
        const held = try fixture.global(realm, "late");
        defer ffi.v8_Global_Dispose(held);
        try interfaces.WindowOrWorkerGlobalScope.call_queueMicrotask(window, .{ .function = runtime.JSValue.fromHandle(@ptrCast(held)) });
    }
};

test "evt657 r6: a microtask queued as a checkpoint ends waits for the next one, ahead of what is queued after it" {
    for ([_]u64{ 0, 657 }) |cluster| {
        var at_end: AtCheckpointEnd = .{};
        var page = try fixture.Page.makeWith(.{ .agent_cluster = cluster, .hooks = &AtCheckpointEnd.hooks, .host = &at_end });
        defer page.end();
        var host: Host = .{ .page = &page };
        try host.define(page.realm);
        try fixture.ok(page.realm, "globalThis.late = () => note(1); 'ok'");
        for ([_][]const u8{
            // One that ran microtasks of V8's, one that ran the host's, and one that ran none.
            "Promise.resolve().then(() => note(0)); 'ok'",
            "queueMicrotask(() => note(0)); 'ok'",
            "note(0); 'ok'",
        }) |first| {
            at_end.realm = page.realm;
            try fixture.ok(page.realm, first);
            if (at_end.failed) |err| return err;
            // One job in between: were the checkpoint's own microtask still
            // counted as running, the two counts would agree and note(3)
            // would run with note(1), before it.
            try fixture.ok(page.realm, "Promise.resolve().then(() => note(2)); queueMicrotask(() => note(3)); 'ok'");
            try host.expect(&.{ 0, 1, 2, 3 });
        }
    }
}

test "evt657 r6: the microtasks that wait when their agent ends: the realm's are dropped once, the agent's own run or are freed" {
    var page = try fixture.Page.make();
    var ended = false;
    defer if (!ended) page.end();
    var host: Host = .{ .page = &page };
    try host.define(page.realm);
    // Queued from native code: no checkpoint follows.
    for ([_]u8{ 1, 3 }) |number| try engine.queueAgentMicrotask(page.realm, Host.Step.run, &host.steps[number]);
    for ([_]u8{ 2, 4 }) |number| try engine.queueRealmMicrotask(page.realm, &Host.Step.realm_steps, &host.steps[number]);
    try engine.queueAgentMicrotask(page.realm, Host.Step.run, &host.steps[5]);
    ended = true;
    page.end();
    try testing.expectEqual(@as(u32, 1), host.steps[2].dropped);
    try testing.expectEqual(@as(u32, 1), host.steps[4].dropped);
    // The agent's last checkpoint ran its own, in their order.
    try host.expect(&.{ 1, 3, 5 });
}
