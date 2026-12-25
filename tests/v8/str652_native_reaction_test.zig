//! A native promise reaction (engine.reactToPromise) on V8 (lane str652,
//! GitHub #652).
//!
//! WebIDL "react to" a promise is PerformPromiseThen with steps the host
//! gives. It used to make two constructible functions per reaction from
//! fresh templates (v8::Function::New: a FunctionTemplateInfo, an SFI, a
//! JSFunction and a prototype object each), a holder Array and two
//! Externals - about 21,900 instructions a reaction (two-point, Linux),
//! more than Chrome's whole streams.enqueue-read operation. Now each
//! reaction is ONE prototype-less function, used as both onFulfilled and
//! onRejected, whose [[data]] is an instance of the isolate's reaction holder
//! template carrying the record and the promise; the outcome is the
//! promise's [[PromiseState]] when the job runs. (A call-as-function object
//! was cheaper still, but V8 calls one through a native builtin that stack
//! traces show: the probe test below caught it.)
//!
//! What must not change, and is pinned here: the steps run in the reacting
//! realm, in the order of the promise's reactions (FIFO with script's own
//! then()); exactly one of fulfilled, rejected and dropped runs - when the
//! promise settles, when the reacting realm ends first (also between the
//! settle and the job), when the agent ends with the job queued; rejection
//! tracking sees the reaction as a handler; script a step runs sees no frame
//! of the reaction. realm_end_finalize_test.zig pins the collected and
//! realm-end ends.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const protocol = @import("engine");
const interfaces = @import("interfaces");

/// What HostPromiseRejectionTracker was told, in order: 'r' reject, 'h'
/// handle.
const Tracker = struct {
    ops: [64]u8 = undefined,
    len: usize = 0,

    fn track(_: ?*anyopaque, _: runtime.Context, promise: protocol.Owned, operation: protocol.RejectionOperation, reason: ?protocol.Owned, _: bool) void {
        promise.release();
        if (reason) |r| r.release();
        if (tracker.len < tracker.ops.len) {
            tracker.ops[tracker.len] = switch (operation) {
                .reject => 'r',
                .handle => 'h',
            };
            tracker.len += 1;
        }
    }

    fn seen(self: *const Tracker) []const u8 {
        return self.ops[0..self.len];
    }
};

/// The test's rejection log (the tracker hook carries no host pointer).
var tracker: Tracker = .{};

const window_agent_hooks: protocol.HostHooks = .{ .promiseRejectionTracker = Tracker.track };

var test_isolate: ?*ffi.Isolate = null;
var test_agent: test_process.TestAgent = .{ .reset = reset };

fn reset() void {
    test_isolate = null;
    tracker = .{};
}

fn agent() !*ffi.Isolate {
    const i = try test_agent.open(.{ .hooks = &window_agent_hooks });
    if (test_isolate == null) {
        _ = try v8.context_manager.getOrCreate(test_agent.context.?, std.heap.page_allocator);
        test_isolate = i;
    }
    return test_isolate.?;
}

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

fn windowRealm() !runtime.Context {
    return windowRealmIn(null);
}

/// A same-origin frame's realm under `parent`.
fn frameRealm(parent: runtime.Context) !runtime.Context {
    return windowRealmIn(parent);
}

fn realmOptions(isolate: *ffi.Isolate, parent: ?runtime.Context) protocol.WindowRealmOptions {
    return .{
        .agent_cluster_cross_origin_isolated = true,
        .agent = @ptrCast(isolate),
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://example.test",
        .global_this = .new_window_proxy,
        .parent = parent,
        .create_global_object = WindowHost.createGlobalObject,
        .host = null,
    };
}

fn windowRealmIn(parent: ?runtime.Context) !runtime.Context {
    const isolate = try agent();
    const options = realmOptions(isolate, parent);
    return protocol.createWindowRealm(&options);
}

const Ignored = struct {
    fn report(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}
    const reporter: protocol.Reporter = .{ .report = report, .host = null };
};

fn evalOwned(r: runtime.Context, source: []const u8) !protocol.Owned {
    return protocol.evaluateClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn run(r: runtime.Context, source: []const u8) !void {
    try protocol.runClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn evalString(r: runtime.Context, source: []const u8) ![]u8 {
    return protocol.evaluateClassicScriptToString(r, .{ .utf8 = source }, "", null, std.testing.allocator, Ignored.reporter);
}

fn expectEval(r: runtime.Context, source: []const u8, expected: []const u8) !void {
    const got = try evalString(r, source);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

/// `name` = `value` on `realm`'s global object.
fn setGlobal(realm: runtime.Context, name: []const u8, value: runtime.JSValue) !void {
    const global = try evalOwned(realm, "globalThis");
    defer global.release();
    try protocol.setProperty(realm, global.value, name, value);
}

fn checkpoint(r: runtime.Context) !void {
    try protocol.performMicrotaskCheckpoint(r.agent.?);
}

/// What a reaction's steps saw.
const Reaction = struct {
    fulfilled: usize = 0,
    rejected: usize = 0,
    dropped: usize = 0,
    /// The current realm while the step ran.
    realm: ?runtime.Context = null,
    /// String(the settled value), as the step saw it.
    value_seen: [32]u8 = undefined,
    value_len: usize = 0,
    /// When set: this realm's `log.join()` as the step ran.
    log_realm: ?runtime.Context = null,
    log_seen: [64]u8 = undefined,
    log_len: usize = 0,
    /// When set: run in the current realm by the step, its string kept.
    script: ?[]const u8 = null,
    script_seen: [1024]u8 = undefined,
    script_len: usize = 0,

    fn step(self: *Reaction, value: runtime.JSValue) void {
        self.realm = protocol.currentRealm();
        if (self.realm) |r| {
            if (setGlobal(r, "str652Seen", value)) |_| {
                if (evalString(r, "String(str652Seen)")) |got| {
                    defer std.testing.allocator.free(got);
                    const n = @min(got.len, self.value_seen.len);
                    @memcpy(self.value_seen[0..n], got[0..n]);
                    self.value_len = n;
                } else |_| {}
            } else |_| {}
        }
        if (self.log_realm) |r| {
            const got = evalString(r, "log.join()") catch return;
            defer std.testing.allocator.free(got);
            const n = @min(got.len, self.log_seen.len);
            @memcpy(self.log_seen[0..n], got[0..n]);
            self.log_len = n;
        }
        if (self.script) |source| {
            const got = evalString(self.realm.?, source) catch return;
            defer std.testing.allocator.free(got);
            const n = @min(got.len, self.script_seen.len);
            @memcpy(self.script_seen[0..n], got[0..n]);
            self.script_len = n;
        }
    }

    fn onFulfilled(data: ?*anyopaque, value: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.fulfilled += 1;
        self.step(value);
    }

    fn onRejected(data: ?*anyopaque, value: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.rejected += 1;
        self.step(value);
    }

    fn onDropped(data: ?*anyopaque) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }

    const all: protocol.PromiseReactionSteps = .{ .fulfilled = onFulfilled, .rejected = onRejected, .dropped = onDropped };

    fn total(self: Reaction) usize {
        return self.fulfilled + self.rejected + self.dropped;
    }

    fn valueSeen(self: *const Reaction) []const u8 {
        return self.value_seen[0..self.value_len];
    }

    fn logSeen(self: *const Reaction) []const u8 {
        return self.log_seen[0..self.log_len];
    }

    fn scriptSeen(self: *const Reaction) []const u8 {
        return self.script_seen[0..self.script_len];
    }
};

fn sameRealm(a: ?runtime.Context, b: runtime.Context) bool {
    const got = a orelse return false;
    return got.engine_ctx == b.engine_ctx;
}

// ============================================================================
// Engaged: one callable per reaction, no function
// ============================================================================

test "a native reaction is one callable of the isolate's reaction template" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const callables_before = ffi.v8_Debug_ReactionCallables(isolate);

    var settled = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&settled);
    try protocol.resolvePromise(&settled, runtime.JSValue.fromNumber(1));
    var pending = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&pending);
    const rejected = try evalOwned(w, "(() => { const p = Promise.reject(2); p.catch(() => {}); return p; })()");
    defer rejected.release();

    var reactions: [3]Reaction = .{ .{}, .{}, .{} };
    try protocol.reactToPromise(w, settled.promiseValue().?, &Reaction.all, &reactions[0]);
    try protocol.reactToPromise(w, pending.promiseValue().?, &Reaction.all, &reactions[1]);
    try protocol.reactToPromise(w, rejected.value, &Reaction.all, &reactions[2]);
    try protocol.resolvePromise(&pending, runtime.JSValue.fromNumber(3));
    try checkpoint(w);

    try std.testing.expectEqual(@as(u64, 3), ffi.v8_Debug_ReactionCallables(isolate) - callables_before);
    try std.testing.expectEqual(@as(usize, 1), reactions[0].fulfilled);
    try std.testing.expectEqualStrings("1", reactions[0].valueSeen());
    try std.testing.expectEqual(@as(usize, 1), reactions[1].fulfilled);
    try std.testing.expectEqualStrings("3", reactions[1].valueSeen());
    try std.testing.expectEqual(@as(usize, 1), reactions[2].rejected);
    try std.testing.expectEqualStrings("2", reactions[2].valueSeen());
    for (reactions) |r| try std.testing.expectEqual(@as(usize, 1), r.total());
}

// ============================================================================
// The reacting realm and the reactions' order
// ============================================================================

test "steps run in the reacting realm, in FIFO order with script's then(), on another realm's promise a third realm's script resolves" {
    defer test_agent.close();
    const page = try windowRealm();
    defer protocol.destroyWindowRealm(page, .global_detached);
    const owner = try frameRealm(page);
    const resolver = try frameRealm(page);
    const reacting = try frameRealm(page);

    try run(owner, "globalThis.log = []; globalThis.p = new Promise(r => { globalThis.res = r; }); p.then(() => log.push('first'));");
    const promise = try evalOwned(owner, "p");
    defer promise.release();
    var reaction: Reaction = .{ .log_realm = owner };
    try protocol.reactToPromise(reacting, promise.value, &Reaction.all, &reaction);
    try run(owner, "p.then(() => log.push('last'));");

    const res = try evalOwned(owner, "res");
    defer res.release();
    try setGlobal(resolver, "resolveIt", res.value);
    try run(resolver, "resolveIt(7);");
    try checkpoint(page);

    try std.testing.expectEqual(@as(usize, 1), reaction.fulfilled);
    try std.testing.expectEqualStrings("7", reaction.valueSeen());
    try std.testing.expect(sameRealm(reaction.realm, reacting));
    try std.testing.expectEqualStrings("first", reaction.logSeen());
    try expectEval(owner, "log.join()", "first,last");
}

test "a reaction on an already-settled promise runs after the jobs queued before it and before those queued after" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    try run(w, "globalThis.log = []; globalThis.p = Promise.resolve(5); Promise.resolve().then(() => log.push('before'));");
    const promise = try evalOwned(w, "p");
    defer promise.release();
    var reaction: Reaction = .{ .log_realm = w };
    try protocol.reactToPromise(w, promise.value, &Reaction.all, &reaction);
    try run(w, "Promise.resolve().then(() => log.push('after'));");
    try checkpoint(w);
    try std.testing.expectEqualStrings("before", reaction.logSeen());
    try expectEval(w, "log.join()", "before,after");
    try std.testing.expect(sameRealm(reaction.realm, w));
}

// ============================================================================
// The ends: exactly one of fulfilled, rejected and dropped
// ============================================================================

test "a reaction whose realm ends after its promise settled and before its job ran is dropped once and runs no step" {
    defer test_agent.close();
    const page = try windowRealm();
    defer protocol.destroyWindowRealm(page, .global_detached);
    var capability = try protocol.createPromise(page);
    defer protocol.releasePromiseCapability(&capability);
    const frame = try frameRealm(page);
    var reaction: Reaction = .{};
    try protocol.reactToPromise(frame, capability.promiseValue().?, &Reaction.all, &reaction);
    // The job is queued now; the realm ends before any checkpoint.
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(1));
    protocol.destroyWindowRealm(frame, .global_detached);
    try std.testing.expectEqual(@as(usize, 1), reaction.dropped);
    try checkpoint(page);
    try std.testing.expectEqual(@as(usize, 0), reaction.fulfilled);
    try std.testing.expectEqual(@as(usize, 1), reaction.total());
}

test "reactions whose jobs are queued when their agent ends are dropped once each, and their queued jobs run nothing" {
    var reactions: [2]Reaction = .{ .{}, .{} };
    {
        // The realm ends with the agent, before it, as a Browser ends its
        // page agent (TestAgent.windowRealm): no checkpoint ever runs.
        defer test_agent.close();
        const isolate = try agent();
        const options = realmOptions(isolate, null);
        const w = try test_agent.windowRealm(&options);
        var settled = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&settled);
        try protocol.resolvePromise(&settled, runtime.JSValue.fromNumber(1));
        var pending = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&pending);
        try protocol.reactToPromise(w, settled.promiseValue().?, &Reaction.all, &reactions[0]);
        try protocol.reactToPromise(w, pending.promiseValue().?, &Reaction.all, &reactions[1]);
        try protocol.resolvePromise(&pending, runtime.JSValue.fromNumber(2));
    }
    for (reactions) |r| {
        try std.testing.expectEqual(@as(usize, 1), r.dropped);
        try std.testing.expectEqual(@as(usize, 1), r.total());
    }
}

// ============================================================================
// Rejection tracking
// ============================================================================

test "a native reaction is a handler to HostPromiseRejectionTracker: before the rejection, after it, and not on another promise" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    tracker = .{};

    // Reacted to before it rejects: never reported.
    var early = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&early);
    var reacted_early: Reaction = .{};
    try protocol.reactToPromise(w, early.promiseValue().?, &Reaction.all, &reacted_early);
    const reason = try protocol.createSimpleException(w, .TypeError, "early");
    defer reason.release();
    try protocol.rejectPromise(&early, reason.value);
    try checkpoint(w);
    try std.testing.expectEqualStrings("", tracker.seen());
    try std.testing.expectEqual(@as(usize, 1), reacted_early.rejected);

    // Rejected with no handler: reported; a native reaction added later is
    // the handle operation.
    const late = try evalOwned(w, "Promise.reject(new Error('late'))");
    defer late.release();
    try std.testing.expectEqualStrings("r", tracker.seen());
    var reacted_late: Reaction = .{};
    try protocol.reactToPromise(w, late.value, &Reaction.all, &reacted_late);
    try std.testing.expectEqualStrings("rh", tracker.seen());
    try checkpoint(w);
    try std.testing.expectEqual(@as(usize, 1), reacted_late.rejected);

    // A rejection nothing reacts to is still reported.
    try run(w, "Promise.reject(3);");
    try std.testing.expectEqualStrings("rhr", tracker.seen());
}

// ============================================================================
// Detached frames
// ============================================================================

test "a reaction on a promise of a frame whose navigable was destroyed runs when the promise settles" {
    defer test_agent.close();
    const page = try windowRealm();
    defer protocol.destroyWindowRealm(page, .global_detached);
    const frame = try frameRealm(page);
    var capability = try protocol.createPromise(frame);
    defer protocol.releasePromiseCapability(&capability);
    var reaction: Reaction = .{};
    try protocol.reactToPromise(page, capability.promiseValue().?, &Reaction.all, &reaction);
    protocol.detachWindowRealm(frame);
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(4));
    try checkpoint(page);
    try std.testing.expectEqual(@as(usize, 1), reaction.fulfilled);
    try std.testing.expectEqualStrings("4", reaction.valueSeen());
    try std.testing.expect(sameRealm(reaction.realm, page));
}

test "a reaction a detached frame makes on its page's promise runs its steps in the frame's realm" {
    defer test_agent.close();
    const page = try windowRealm();
    defer protocol.destroyWindowRealm(page, .global_detached);
    const frame = try frameRealm(page);
    protocol.detachWindowRealm(frame);
    var capability = try protocol.createPromise(page);
    defer protocol.releasePromiseCapability(&capability);
    var reaction: Reaction = .{};
    try protocol.reactToPromise(frame, capability.promiseValue().?, &Reaction.all, &reaction);
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(5));
    try checkpoint(page);
    try std.testing.expectEqual(@as(usize, 1), reaction.fulfilled);
    try std.testing.expect(sameRealm(reaction.realm, frame));
}

// ============================================================================
// Script never reaches the callable
// ============================================================================

test "script a reaction's step runs sees no frame of the reaction's callable, and the step runs once" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    var capability = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&capability);
    var reaction: Reaction = .{ .script =
        \\(function probe() {
        \\  const saved = Error.prepareStackTrace;
        \\  Error.prepareStackTrace = (e, frames) => frames;
        \\  const frames = new Error().stack;
        \\  Error.prepareStackTrace = saved;
        \\  return String(frames.filter(f => !f.isToplevel() && f.getFunction() !== probe).length);
        \\})()
    };
    try protocol.reactToPromise(w, capability.promiseValue().?, &Reaction.all, &reaction);
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(1));
    try checkpoint(w);
    try std.testing.expectEqual(@as(usize, 1), reaction.fulfilled);
    // Only the probe's own frame and the script's top level: no frame of a
    // native callable.
    try std.testing.expectEqualStrings("0", reaction.scriptSeen());
}
