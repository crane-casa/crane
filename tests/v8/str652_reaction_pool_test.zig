//! A realm's pool of native promise reaction functions (lane str652, GitHub
//! #652, batch B1b).
//!
//! A native reaction (engine.reactToPromise) is one prototype-less function
//! whose [[data]] is a holder carrying the reaction's record (B1). Making
//! that function - a FunctionTemplateInfo, an SFI and a JSFunction - was most
//! of what a reaction still cost. V8 calls a reaction's handler once, when
//! its promise settles, and never again, so a function whose reaction ended
//! by its own settlement is free: the realm keeps it, its holder WEAK, and
//! the next reaction of the realm re-arms it - as Blink reuses one
//! ThenCallable per stream controller (readable_stream_default_controller.cc).
//!
//! What must hold, pinned here: in steady state no function is made; a
//! function whose reaction ended any other way - its realm's end, the
//! collector, a disarm - is never re-armed, and its stale job runs nothing;
//! re-arming inside the old reaction's own step runs each reaction once; the
//! realm's end lets go of its pool. tests/html/str652_reaction_pool_test.zig
//! pins that a removed frame with a non-empty pool is collected.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const protocol = @import("engine");
const interfaces = @import("interfaces");

const window_agent_hooks: protocol.HostHooks = .{};

var test_isolate: ?*ffi.Isolate = null;
var test_agent: test_process.TestAgent = .{ .reset = reset };

fn reset() void {
    test_isolate = null;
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

fn frameRealm(parent: runtime.Context) !runtime.Context {
    return windowRealmIn(parent);
}

fn windowRealmIn(parent: ?runtime.Context) !runtime.Context {
    const isolate = try agent();
    return protocol.createWindowRealm(&.{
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
    });
}

const Ignored = struct {
    fn report(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}
    const reporter: protocol.Reporter = .{ .report = report, .host = null };
};

fn evalOwned(r: runtime.Context, source: []const u8) !protocol.Owned {
    return protocol.evaluateClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn checkpoint(r: runtime.Context) !void {
    try protocol.performMicrotaskCheckpoint(r.agent.?);
}

const Counts = struct {
    made: u64,
    rearmed: u64,
    released: u64,

    fn now(isolate: *ffi.Isolate) Counts {
        return .{
            .made = ffi.v8_Debug_ReactionFunctionsMade(isolate),
            .rearmed = ffi.v8_Debug_ReactionsRearmed(isolate),
            .released = ffi.v8_Debug_ReactionPoolReleased(isolate),
        };
    }

    fn since(self: Counts, isolate: *ffi.Isolate) Counts {
        const n = now(isolate);
        return .{ .made = n.made - self.made, .rearmed = n.rearmed - self.rearmed, .released = n.released - self.released };
    }
};

/// What a reaction's steps saw; `then`, when set, reacts again from inside
/// the fulfilled step (to `then_promise`, with `then_reaction`).
const Reaction = struct {
    fulfilled: usize = 0,
    rejected: usize = 0,
    dropped: usize = 0,
    realm: ?runtime.Context = null,
    then_promise: ?runtime.JSValue = null,
    then_reaction: ?*Reaction = null,

    fn onFulfilled(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.fulfilled += 1;
        if (self.then_promise) |p| {
            protocol.reactToPromise(self.realm.?, p, &all, self.then_reaction.?) catch {};
        }
    }

    fn onRejected(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.rejected += 1;
    }

    fn onDropped(data: ?*anyopaque) void {
        const self: *Reaction = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }

    const all: protocol.PromiseReactionSteps = .{ .fulfilled = onFulfilled, .rejected = onRejected, .dropped = onDropped };

    fn total(self: Reaction) usize {
        return self.fulfilled + self.rejected + self.dropped;
    }
};

test "reactions one after another re-arm the realm's pooled function and make none" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const start = Counts.now(isolate);
    var reactions: [200]Reaction = @splat(.{});
    for (&reactions) |*r| {
        var capability = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&capability);
        try protocol.reactToPromise(w, capability.promiseValue().?, &Reaction.all, r);
        try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(1));
        try checkpoint(w);
    }
    for (reactions) |r| {
        try std.testing.expectEqual(@as(usize, 1), r.fulfilled);
        try std.testing.expectEqual(@as(usize, 1), r.total());
    }
    const seen = start.since(isolate);
    // The first reaction makes its function; every later one re-arms it.
    try std.testing.expectEqual(@as(u64, 1), seen.made);
    try std.testing.expectEqual(@as(u64, 199), seen.rearmed);
}

test "a function re-armed inside its own reaction's step runs the new reaction once and the old one never again" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    var first = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&first);
    var second = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&second);
    var inner: Reaction = .{};
    var outer: Reaction = .{ .realm = w, .then_promise = second.promiseValue().?, .then_reaction = &inner };
    const start = Counts.now(isolate);
    try protocol.reactToPromise(w, first.promiseValue().?, &Reaction.all, &outer);
    try protocol.resolvePromise(&first, runtime.JSValue.fromNumber(1));
    try checkpoint(w);
    try protocol.resolvePromise(&second, runtime.JSValue.fromNumber(2));
    try checkpoint(w);
    try std.testing.expectEqual(@as(usize, 1), outer.fulfilled);
    try std.testing.expectEqual(@as(usize, 1), outer.total());
    try std.testing.expectEqual(@as(usize, 1), inner.fulfilled);
    try std.testing.expectEqual(@as(usize, 1), inner.total());
    const seen = start.since(isolate);
    try std.testing.expectEqual(@as(u64, 1), seen.made);
    try std.testing.expectEqual(@as(u64, 1), seen.rearmed);
}

test "a reaction its realm's end dropped never re-arms, and its stale job runs no step" {
    defer test_agent.close();
    const isolate = try agent();
    const page = try windowRealm();
    defer protocol.destroyWindowRealm(page, .global_detached);
    var capability = try protocol.createPromise(page);
    defer protocol.releasePromiseCapability(&capability);
    const frame = try frameRealm(page);
    var stale: Reaction = .{};
    try protocol.reactToPromise(frame, capability.promiseValue().?, &Reaction.all, &stale);
    protocol.destroyWindowRealm(frame, .global_detached);
    try std.testing.expectEqual(@as(usize, 1), stale.dropped);
    const start = Counts.now(isolate);
    // The page's promise still holds the frame's function: settling it runs
    // the function, which finds no reaction.
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(1));
    try checkpoint(page);
    try std.testing.expectEqual(@as(usize, 1), stale.total());
    // The page's own reactions go on with functions of the page.
    var later: Reaction = .{};
    var next = try protocol.createPromise(page);
    defer protocol.releasePromiseCapability(&next);
    try protocol.reactToPromise(page, next.promiseValue().?, &Reaction.all, &later);
    try protocol.resolvePromise(&next, runtime.JSValue.fromNumber(2));
    try checkpoint(page);
    try std.testing.expectEqual(@as(usize, 1), later.fulfilled);
    const seen = start.since(isolate);
    try std.testing.expectEqual(@as(u64, 0), seen.rearmed);
    try std.testing.expectEqual(@as(u64, 1), seen.made);
}

test "a reaction whose function the collector took is dropped and its function is never pooled" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    var gone: Reaction = .{};
    {
        const promise = try evalOwned(w, "new Promise(() => {})");
        defer promise.release();
        try protocol.reactToPromise(w, promise.value, &Reaction.all, &gone);
    }
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    try std.testing.expectEqual(@as(usize, 1), gone.dropped);
    const start = Counts.now(isolate);
    var next: Reaction = .{};
    var capability = try protocol.createPromise(w);
    defer protocol.releasePromiseCapability(&capability);
    try protocol.reactToPromise(w, capability.promiseValue().?, &Reaction.all, &next);
    try protocol.resolvePromise(&capability, runtime.JSValue.fromNumber(1));
    try checkpoint(w);
    try std.testing.expectEqual(@as(usize, 1), next.fulfilled);
    const seen = start.since(isolate);
    try std.testing.expectEqual(@as(u64, 1), seen.made);
    try std.testing.expectEqual(@as(u64, 0), seen.rearmed);
}

test "the pool keeps at most its cap of functions and its realm's end lets every one go" {
    defer test_agent.close();
    const isolate = try agent();
    const live_before = ffi.v8_Debug_ReactionPoolLive(isolate);
    const w = try windowRealm();
    const n = 40;
    var capabilities: [n]protocol.PromiseCapability = undefined;
    var reactions: [n]Reaction = @splat(.{});
    for (&capabilities, &reactions) |*c, *r| {
        c.* = try protocol.createPromise(w);
        try protocol.reactToPromise(w, c.promiseValue().?, &Reaction.all, r);
    }
    const start = Counts.now(isolate);
    for (&capabilities) |*c| try protocol.resolvePromise(c, runtime.JSValue.fromNumber(1));
    try checkpoint(w);
    for (&capabilities) |*c| protocol.releasePromiseCapability(c);
    for (reactions) |r| try std.testing.expectEqual(@as(usize, 1), r.fulfilled);
    const settled = start.since(isolate);
    // Forty functions freed at once: the pool keeps its cap, lets the rest go.
    const cap: u64 = 16;
    try std.testing.expectEqual(@as(u64, n - cap), settled.released);
    // Counted directly: the realm's pool holds its cap, and nothing more.
    try std.testing.expectEqual(live_before + cap, ffi.v8_Debug_ReactionPoolLive(isolate));
    protocol.destroyWindowRealm(w, .global_detached);
    try std.testing.expectEqual(@as(u64, n), start.since(isolate).released);
    // The realm's end drained it: none of its holders is pooled any more.
    try std.testing.expectEqual(live_before, ffi.v8_Debug_ReactionPoolLive(isolate));
}

test "a pooled function re-armed leaves the pool: the live count follows give, take and let-go" {
    defer test_agent.close();
    const isolate = try agent();
    const live_before = ffi.v8_Debug_ReactionPoolLive(isolate);
    const w = try windowRealm();
    var first = try protocol.createPromise(w);
    var first_reaction: Reaction = .{};
    try protocol.reactToPromise(w, first.promiseValue().?, &Reaction.all, &first_reaction);
    try protocol.resolvePromise(&first, runtime.JSValue.fromNumber(1));
    try checkpoint(w);
    protocol.releasePromiseCapability(&first);
    // The settled reaction's function is pooled: one live.
    try std.testing.expectEqual(live_before + 1, ffi.v8_Debug_ReactionPoolLive(isolate));
    var second = try protocol.createPromise(w);
    var second_reaction: Reaction = .{};
    try protocol.reactToPromise(w, second.promiseValue().?, &Reaction.all, &second_reaction);
    // Re-armed for the second reaction: out of the pool while it is armed.
    try std.testing.expectEqual(live_before, ffi.v8_Debug_ReactionPoolLive(isolate));
    try protocol.resolvePromise(&second, runtime.JSValue.fromNumber(2));
    try checkpoint(w);
    protocol.releasePromiseCapability(&second);
    try std.testing.expectEqual(live_before + 1, ffi.v8_Debug_ReactionPoolLive(isolate));
    try std.testing.expectEqual(@as(usize, 1), first_reaction.fulfilled);
    try std.testing.expectEqual(@as(usize, 1), second_reaction.fulfilled);
    protocol.destroyWindowRealm(w, .global_detached);
    try std.testing.expectEqual(live_before, ffi.v8_Debug_ReactionPoolLive(isolate));
}
