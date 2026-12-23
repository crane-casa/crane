//! A promise capability on V8 is one handle (lane str652, GitHub #652, batch
//! B3).
//!
//! engine.createPromise kept two realm-tagged Globals to the one JSPromise -
//! the v8::Promise::Resolver and the promise it answers, which are the same
//! object - each made, tagged (a process-wide table under a lock) and later
//! untagged and disposed: part of the 5,100 instructions a native promise
//! cost (two-point, Linux). The capability is one Global now, as it already
//! was once made strong again from its traced cell
//! (keepPromiseCapabilityStrong), and its agent lists it in the place of the
//! tag: a realm's detach finds its own there
//! (protocol_agents.weakenHandlesOf). What must not change, pinned here: the
//! promise settles and reads as before - resolved, rejected, adopting a
//! thenable, after a traced-then-strong round trip - and releasing a
//! capability, settled or not, leaves no handle and no tag behind.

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
    const isolate = try agent();
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = @ptrCast(isolate),
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://example.test",
        .global_this = .new_window_proxy,
        .parent = null,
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

fn run(r: runtime.Context, source: []const u8) !void {
    try protocol.runClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn expectEval(r: runtime.Context, source: []const u8, expected: []const u8) !void {
    const got = try protocol.evaluateClassicScriptToString(r, .{ .utf8 = source }, "", null, std.testing.allocator, Ignored.reporter);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

/// The capability's promise as `name` on `realm`'s global object, with its
/// outcome recorded in `name + 'Seen'` once it settles.
fn expose(realm: runtime.Context, capability: *const protocol.PromiseCapability, name: []const u8) !void {
    const global = try evalOwned(realm, "globalThis");
    defer global.release();
    try protocol.setProperty(realm, global.value, name, capability.promiseValue().?);
    var buf: [160]u8 = undefined;
    try run(realm, try std.fmt.bufPrint(&buf, "{s}.then(v => {{ globalThis.{s}Seen = 'fulfilled ' + String(v); }}, e => {{ globalThis.{s}Seen = 'rejected ' + String(e); }});", .{ name, name, name }));
}

test "a pending capability is one handle in its agent's list, in no table of the process's, and releasing it leaves none" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const tags0 = ffi.v8_Debug_RealmTaggedHandleCount();
    const listed0 = v8.protocol_agents.strongCapabilities(isolate);
    var capabilities: [10]protocol.PromiseCapability = undefined;
    for (&capabilities) |*c| c.* = try protocol.createPromise(w);
    try std.testing.expectEqual(tags0, ffi.v8_Debug_RealmTaggedHandleCount());
    try std.testing.expectEqual(listed0 + capabilities.len, v8.protocol_agents.strongCapabilities(isolate));
    // From the middle, the head and the end of the list, settled and not.
    for ([_]usize{ 5, 9, 0, 4, 6, 1, 8, 2, 7, 3 }, 0..) |i, released| {
        try std.testing.expectEqual(listed0 + capabilities.len - released, v8.protocol_agents.strongCapabilities(isolate));
        if (i % 2 == 0) try protocol.resolvePromise(&capabilities[i], runtime.JSValue.fromNumber(1));
        protocol.releasePromiseCapability(&capabilities[i]);
    }
    try std.testing.expectEqual(listed0, v8.protocol_agents.strongCapabilities(isolate));
    try std.testing.expectEqual(tags0, ffi.v8_Debug_RealmTaggedHandleCount());
}

test "a realm's detach makes its own capabilities weak in one go, and leaves another realm's" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const other = try windowRealm();
    defer protocol.destroyWindowRealm(other, .global_detached);
    const listed0 = v8.protocol_agents.strongCapabilities(isolate);
    // More of them than one batch, the other realm's among them.
    var own: [70]protocol.PromiseCapability = undefined;
    var others: [3]protocol.PromiseCapability = undefined;
    for (&own, 0..) |*c, i| {
        if (i % 30 == 0) others[i / 30] = try protocol.createPromise(other);
        c.* = try protocol.createPromise(w);
    }
    try std.testing.expectEqual(listed0 + 73, v8.protocol_agents.strongCapabilities(isolate));
    {
        // The realm's retained store keeps each promise from here.
        const store = try evalOwned(w, "({})");
        defer store.release();
        const key = v8.context_manager.keyOf(@ptrCast(@alignCast(w.engine_ctx.?))).?;
        v8.protocol_agents.weakenHandlesOf(isolate, @ptrCast(@alignCast(store.value.handle.ptr)), key, "crane:retained", .go);
        try std.testing.expectEqual(listed0 + 3, v8.protocol_agents.strongCapabilities(isolate));
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        for (&own) |*c| try std.testing.expect(c.promiseValue() != null);
    }
    for (0..2) |_| ffi.v8_Isolate_RequestGarbageCollection(isolate);
    for (&own) |*c| try std.testing.expect(c.promiseValue() == null);
    for (&others) |*c| try std.testing.expect(c.promiseValue() != null);
    for (&own) |*c| protocol.releasePromiseCapability(c);
    try std.testing.expectEqual(listed0 + 3, v8.protocol_agents.strongCapabilities(isolate));
    for (&others) |*c| protocol.releasePromiseCapability(c);
    try std.testing.expectEqual(listed0, v8.protocol_agents.strongCapabilities(isolate));
}

test "a one-handle capability resolves, rejects and adopts a thenable as before" {
    defer test_agent.close();
    _ = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const tags0 = ffi.v8_Debug_RealmTaggedHandleCount();
    {
        var resolved = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&resolved);
        var rejected = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&rejected);
        var adopted = try protocol.createPromise(w);
        defer protocol.releasePromiseCapability(&adopted);
        try expose(w, &resolved, "a");
        try expose(w, &rejected, "b");
        try expose(w, &adopted, "c");
        try protocol.resolvePromise(&resolved, runtime.JSValue.fromNumber(4));
        const reason = try protocol.createSimpleException(w, .TypeError, "no");
        defer reason.release();
        try protocol.rejectPromise(&rejected, reason.value);
        const thenable = try evalOwned(w, "({ then(f) { f(5); } })");
        defer thenable.release();
        try protocol.resolvePromise(&adopted, thenable.value);
        try protocol.performMicrotaskCheckpoint(w.agent.?);
        try expectEval(w, "aSeen", "fulfilled 4");
        try expectEval(w, "bSeen", "rejected TypeError: no");
        try expectEval(w, "cSeen", "fulfilled 5");
    }
    try std.testing.expectEqual(tags0, ffi.v8_Debug_RealmTaggedHandleCount());
}

test "a one-handle capability released unsettled leaves its promise pending and nothing held" {
    defer test_agent.close();
    _ = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const tags0 = ffi.v8_Debug_RealmTaggedHandleCount();
    var capability = try protocol.createPromise(w);
    try expose(w, &capability, "p");
    protocol.releasePromiseCapability(&capability);
    try protocol.performMicrotaskCheckpoint(w.agent.?);
    try expectEval(w, "String(globalThis.pSeen)", "undefined");
    try std.testing.expectEqual(tags0, ffi.v8_Debug_RealmTaggedHandleCount());
}
