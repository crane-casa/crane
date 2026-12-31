//! A Window realm that waits for its context (engine.WindowRealmOptions.waits; GitHub #1981), asked of the adapter itself.
//!
//! - Guarded: whoever asks for the context has it made, once, and the Window that was there before is its global object.
//! - Guarded: what an object kept for a script before the context is there after it, through collections, and what it let go of is the collector's.
//! - Guarded: each thing that an object keeps by a name written for the call alone is kept, and let go of by that name.
//! - Guarded: what is on its way to an object before the context keeps it after it, as often as it was kept.
//! - Guarded: an object that the host gave to its wrapper is the realm's until there is one, and the collector's then.
//! - Guarded: a realm that keeps more than a few things gets its context, and all of them are there.
//! - Guarded: a realm that ends without a context frees what was kept for a script.
//! - Guarded: a context that cannot be made for want of memory leaves the realm as it was, and the next one who asks gets it.
//! - Guarded: a realm that waits and cannot be made for want of memory leaves nothing, its Window either.
//! - Guarded: a hold of the agent's teardowns that begins before the realm has its context ends after it.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");

const no_hooks: engine.HostHooks = .{};

fn openAgent() !*engine.Agent {
    test_process.start();
    return engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
}

/// A realm that waits, and its Window. Everything of the realm's own is allocated with `allocator`.
const Page = struct {
    realm: runtime.Context,
    window: *runtime.Instance,

    fn open(agent: *engine.Agent, allocator: std.mem.Allocator) !Page {
        var window: ?*runtime.Instance = null;
        const Host = struct {
            fn create(realm: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
                const made: *?*runtime.Instance = @ptrCast(@alignCast(host.?));
                // There is no global yet.
                if (global_this != .undefined) return null;
                made.* = interfaces.Window.init(std.heap.c_allocator, realm) catch null;
                return made.*;
            }
        };
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://waiting.test",
            .create_global_object = Host.create,
            .host = @ptrCast(&window),
            .waits = true,
        });
        return .{ .realm = realm, .window = window.? };
    }

    fn close(self: Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = report });
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn collect(self: Page) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        try engine.performMicrotaskCheckpoint(self.realm.agent.?);
        for (0..2) |_| try engine.runInRealm(self.realm, Collect.steps, self.realm.agent.?);
    }
};

/// An object of a realm, which may be gone.
const Watched = struct {
    instance: *runtime.Instance,
    generation: u64,

    fn make(page: Page) !Watched {
        const made = try interfaces.Headers.init(std.heap.c_allocator, page.realm);
        return .{ .instance = made, .generation = runtime.SlabAllocator.generationOf(made) };
    }

    fn isThere(self: Watched) bool {
        return runtime.SlabAllocator.generationOf(self.instance) == self.generation;
    }
};

test "whoever asks a realm that waits for its context has it made, once" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, std.heap.c_allocator);
    defer page.close();
    try testing.expect(page.realm.engine_ctx == null and page.realm.hasEngine());
    try page.expect("window === globalThis && self === window && Object.prototype.toString.call(window)", "[object Window]");
    const context = page.realm.engine_ctx.?;
    try testing.expectEqual(context, page.realm.engineContext().?);
    // The Window's wrapper is its global object.
    const held = try engine.retainValue(page.realm, .{ .instance = page.window });
    defer held.release();
    const global = try engine.evaluateClassicScript(page.realm, .{ .utf8 = "window" }, "", null, .{ .report = Page.report });
    defer global.release();
    try testing.expect(engine.sameValue(page.realm, held.value, global.value));
}

test "what was kept for a script before the context is there after it" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, std.heap.c_allocator);
    defer page.close();
    const kept: Watched = try .make(page);
    const keeps: Watched = try .make(page);
    const replaced: Watched = try .make(page);
    const let_go: Watched = try .make(page);
    // An owner that is itself kept, and one edge that was drawn before its owner's own.
    try engine.traceChildChecked(keeps.instance, kept.instance, .{ .name = "kept" });
    try engine.traceChildChecked(page.window, keeps.instance, .{ .name = "keeps" });
    try engine.traceChildChecked(page.window, replaced.instance, .{ .name = "one" });
    try engine.traceChildChecked(page.window, let_go.instance, .{ .name = "two" });
    try testing.expect(engine.hasWrapper(kept.instance));
    try engine.traceChildChecked(page.window, keeps.instance, .{ .name = "one" });
    engine.forgetTracedChild(page.window, .{ .name = "two" });
    // None of it has made the context.
    try testing.expect(page.realm.engine_ctx == null);

    try page.collect();
    try testing.expect(page.realm.engine_ctx != null);
    try testing.expect(kept.isThere() and keeps.isThere());
    try testing.expect(!replaced.isThere() and !let_go.isThere());
}

test "a name that was written for the call alone is the edge's own" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    // As a font set names each of its faces, in memory that is the next name's after the call.
    var buffer: [16]u8 = undefined;
    var kept: [5]Watched = undefined;
    for (&kept, 0..) |*one, n| {
        one.* = try .make(page);
        try engine.traceChildChecked(page.window, one.instance, .{ .name = try std.fmt.bufPrint(&buffer, "kept:{d}", .{n}) });
    }
    // Another in the place of one, and one that is let go of.
    const instead: Watched = try .make(page);
    try engine.traceChildChecked(page.window, instead.instance, .{ .name = try std.fmt.bufPrint(&buffer, "kept:{d}", .{1}) });
    engine.forgetTracedChild(page.window, .{ .name = try std.fmt.bufPrint(&buffer, "kept:{d}", .{3}) });
    @memset(&buffer, 'x');
    try testing.expect(page.realm.engine_ctx == null);

    try page.collect();
    try testing.expect(page.realm.engine_ctx != null);
    for (kept, [_]bool{ true, false, true, false, true }) |one, stays| try testing.expectEqual(stays, one.isThere());
    try testing.expect(instead.isThere());
    engine.forgetTracedChild(page.window, .{ .name = try std.fmt.bufPrint(&buffer, "kept:{d}", .{0}) });
    try page.collect();
    try testing.expect(!kept[0].isThere() and kept[2].isThere());
}

test "what is on its way to an object before the context keeps it after it" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    const kept: Watched = try .make(page);
    const over: Watched = try .make(page);
    for (0..3) |_| try engine.keepPlatformObjectAliveChecked(kept.instance);
    engine.releasePlatformObject(kept.instance);
    try engine.keepPlatformObjectAliveChecked(over.instance);
    engine.releasePlatformObject(over.instance);
    try testing.expect(page.realm.engine_ctx == null);
    // A script has both, and lets go of them.
    for ([_]Watched{ kept, over }) |one| (try engine.retainValue(page.realm, .{ .instance = one.instance })).release();
    try page.collect();
    try testing.expect(kept.isThere() and !over.isThere());
    engine.releasePlatformObject(kept.instance);
    try page.collect();
    try testing.expect(kept.isThere());
    engine.releasePlatformObject(kept.instance);
    try page.collect();
    try testing.expect(!kept.isThere());
}

test "an object that the host gave to its wrapper is the realm's until there is one" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const ended: Watched = blk: {
        const page = try Page.open(agent, testing.allocator);
        defer page.close();
        const given: Watched = try .make(page);
        (try engine.ownByWrapper(given.instance)).release();
        try testing.expect(page.realm.engine_ctx == null and given.isThere());
        break :blk given;
    };
    try testing.expect(!ended.isThere());

    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    const nobodys: Watched = try .make(page);
    const kept: Watched = try .make(page);
    const child: Watched = try .make(page);
    for ([_]Watched{ nobodys, kept }) |one| (try engine.ownByWrapper(one.instance)).release();
    try engine.keepPlatformObjectAliveChecked(kept.instance);
    try engine.traceChildChecked(kept.instance, child.instance, .{ .name = "child" });
    try testing.expect(page.realm.engine_ctx == null);
    try testing.expect(page.realm.engineContext() != null);
    try testing.expect(nobodys.isThere() and kept.isThere() and child.isThere());
    try page.collect();
    try testing.expect(!nobodys.isThere() and kept.isThere() and child.isThere());
    engine.releasePlatformObject(kept.instance);
    for (0..2) |_| try page.collect();
    try testing.expect(!kept.isThere() and !child.isThere());
}

test "a realm that keeps more than a few things gets its context" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    var kept: [100]Watched = undefined;
    var names: [100][3]u8 = undefined;
    for (&kept, &names, 0..) |*one, *name, n| {
        one.* = try .make(page);
        name.* = .{ 'k', '0' + @as(u8, @intCast(n / 10)), '0' + @as(u8, @intCast(n % 10)) };
        try engine.traceChildChecked(page.window, one.instance, .{ .name = name });
        // The same edge again is the same edge.
        try engine.traceChildChecked(page.window, one.instance, .{ .name = name });
        if (n < 32) try testing.expect(page.realm.engine_ctx == null);
    }
    try testing.expect(page.realm.engine_ctx != null);
    try page.collect();
    for (kept) |one| try testing.expect(one.isThere());
}

test "an owner that is gone gives its place to the next one that keeps the same object" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    const kept: Watched = try .make(page);
    // As a storage is kept by one event after the other that says that it changed.
    for (0..200) |_| {
        const owner: Watched = try .make(page);
        try engine.traceChildChecked(owner.instance, kept.instance, .{ .name = "kept" });
        owner.instance.releaseIfUnwrapped(owner.generation);
        try testing.expect(!owner.isThere() and kept.isThere());
    }
    try testing.expect(page.realm.engine_ctx == null);
    try engine.traceChildChecked(page.window, kept.instance, .{ .name = "kept" });
    try page.expect("typeof Headers", "function");
    try page.collect();
    try testing.expect(kept.isThere());
    engine.forgetTracedChild(page.window, .{ .name = "kept" });
    try page.collect();
    try testing.expect(!kept.isThere());
}

test "a realm that ends without a context frees what was kept for a script" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    const kept: Watched = try .make(page);
    const let_go: Watched = try .make(page);
    try engine.traceChildChecked(page.window, kept.instance, .{ .name = "kept" });
    try engine.traceChildChecked(page.window, let_go.instance, .{ .name = "let go" });
    engine.forgetTracedChild(page.window, .{ .name = "let go" });
    // One that its owner tears down itself.
    const owned: Watched = try .make(page);
    try engine.traceChildChecked(page.window, owned.instance, .{ .name = "owned" });
    runtime.gc.releaseOwned(owned.instance);
    const window: Watched = .{ .instance = page.window, .generation = runtime.SlabAllocator.generationOf(page.window) };
    page.close();
    try testing.expect(page.realm.engine_ctx == null and !page.realm.hasEngine());
    try testing.expect(!kept.isThere() and !let_go.isThere() and !owned.isThere() and !window.isThere());
}

test "a realm whose context cannot be made waits on" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    var left: usize = 0;
    var failed: usize = 0;
    while (failed < 2000) : (failed += 1) {
        var failing: testing.FailingAllocator = .init(std.heap.c_allocator, .{});
        {
            const page = try Page.open(agent, failing.allocator());
            defer page.close();
            const kept: Watched = try .make(page);
            try engine.traceChildChecked(page.window, kept.instance, .{ .name = "kept" });
            failing.fail_index = failing.alloc_index + failed;
            const made = page.realm.engineContext();
            const met = failing.has_induced_failure;
            failing.fail_index = std.math.maxInt(usize);
            if (made == null) {
                try testing.expect(page.realm.engine_ctx == null and page.realm.hasEngine() and kept.isThere());
                try testing.expect(page.realm.engineContext() != null);
            }
            try page.collect();
            try testing.expect(kept.isThere());
            try page.expect("window === globalThis", "true");
            if (!met) left += 1;
        }
        try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
        if (left > 0) break;
    }
    // Each allocation of the making failed once.
    try testing.expect(left > 0 and failed > 0);
}

test "a realm that waits and cannot be made for want of memory leaves nothing" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const Host = struct {
        fn create(realm: runtime.Context, _: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
            const made: *?*runtime.Instance = @ptrCast(@alignCast(host.?));
            made.* = interfaces.Window.init(std.heap.c_allocator, realm) catch null;
            return made.*;
        }
    };
    var windows: usize = 0;
    for (0..2000) |n| {
        var failing: testing.FailingAllocator = .init(std.heap.c_allocator, .{ .fail_index = n });
        var window: ?*runtime.Instance = null;
        const realm = engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = failing.allocator(),
            .from_snapshot = false,
            .timer = null,
            .create_global_object = Host.create,
            .host = @ptrCast(&window),
            .waits = true,
        }) catch {
            if (window) |made| {
                windows += 1;
                try testing.expect(runtime.instance_lifecycle.isCleanedUp(made));
            }
            try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
            continue;
        };
        engine.destroyWindowRealm(realm, .global_detached);
        break;
    } else return error.NeverMade;
    // Something failed behind the Window's making.
    try testing.expect(windows > 0);
}

test "a hold of the agent's teardowns that begins before the context ends after it" {
    const agent = try openAgent();
    defer engine.destroyAgent(agent);
    const page = try Page.open(agent, testing.allocator);
    defer page.close();
    engine.deferTeardowns(page.realm);
    try testing.expect(page.realm.engineContext() != null);
    engine.resumeTeardowns(page.realm);
    try page.collect();
    try page.expect("window === globalThis", "true");
}
