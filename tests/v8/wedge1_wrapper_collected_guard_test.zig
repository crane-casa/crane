//! The Debug guard of GitHub #604 (lane wedge1, [rulings wedge1-2, wedge1-5])
//! reads one mark: instance_lifecycle.wrapper_collected, which the V8
//! adapter's wrapper cache sets in the collection's pause when it takes the
//! wrapper of a non-node instance that lives on - its teardown owed to the
//! agent's safe point - and which a new wrap clears, counted
//! (diagnosticCounters' `rewraps_after_collection`).
//!
//! The mark must be exact: set for exactly such an instance, and never for
//! one a collection left alone, or the guard would panic in the wrong place
//! (protocol_tracing's traced-value read, runtime.Instance.releaseIfUnwrapped)
//! or stay quiet where the half-torn read happens.
//!
//! The teardowns are held (engine.holdTeardowns) so the instance outlives
//! its wrapper for the test to look at, as a binding call's depth makes it
//! outlive it in production.

const std = @import("std");
const builtin = @import("builtin");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const protocol = @import("engine");
const interfaces = @import("interfaces");

/// The test's own agent, ended with the test (test_process.TestAgent).
var test_agent: test_process.TestAgent = .{};

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Ignored = struct {
    fn report(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}
    const reporter: protocol.Reporter = .{ .report = report, .host = null };
};

fn openRealm() !runtime.Context {
    _ = try test_agent.open(.{});
    return test_agent.windowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = test_agent.agent(),
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://example.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
}

fn run(realm: runtime.Context, source: []const u8) !void {
    try protocol.runClassicScript(realm, .{ .utf8 = source }, "", null, Ignored.reporter);
}

/// The instance behind the global `name`, with no handle of the test's left.
fn instanceOf(realm: runtime.Context, name: []const u8) !*runtime.Instance {
    const value = try protocol.evaluateClassicScript(realm, .{ .utf8 = name }, "", null, Ignored.reporter);
    defer value.release();
    return protocol.convertToPlatformObject(realm, value.value) orelse error.NotAPlatformObject;
}

fn counter(name: []const u8) !i64 {
    const counters = try protocol.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return error.NoSuchCounter;
}

test "a collection that takes the wrapper of an instance whose teardown it owes marks it wrapper-collected, and a new wrap clears and counts it" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    defer test_agent.close();
    const realm = try openRealm();
    try run(realm, "globalThis.target = new EventTarget(); globalThis.kept = new EventTarget();");
    const dropped = try instanceOf(realm, "target");
    const kept = try instanceOf(realm, "kept");
    const generation = runtime.SlabAllocator.generationOf(dropped);
    try run(realm, "globalThis.target = null;");

    const rewraps_before = try counter("rewraps_after_collection");
    {
        // The teardowns wait: the instance outlives the wrapper the
        // collection takes.
        const hold = protocol.holdTeardowns(realm);
        defer hold.release();
        protocol.requestGarbageCollection(test_agent.agent());
        protocol.requestGarbageCollection(test_agent.agent());
        try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(dropped));
        try testing.expect(runtime.instance_lifecycle.isWrapperCollected(dropped));
        // The wrapper script still reaches is no collected one.
        try testing.expect(!runtime.instance_lifecycle.isWrapperCollected(kept));

        // A new wrap of it: a new wrapper owns it, without what the old one
        // carried - counted, and the mark goes.
        const again = try protocol.retainValue(realm, .{ .instance = dropped });
        defer again.release();
        try testing.expect(!runtime.instance_lifecycle.isWrapperCollected(dropped));
        try testing.expectEqual(rewraps_before + 1, try counter("rewraps_after_collection"));
    }
}

test "a collection that finds every wrapper reached marks nothing" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    defer test_agent.close();
    const realm = try openRealm();
    try run(realm, "globalThis.kept = [new EventTarget(), new AbortController().signal, new CustomEvent('x', { detail: {} })];");
    const first = blk: {
        const value = try protocol.evaluateClassicScript(realm, .{ .utf8 = "kept[0]" }, "", null, Ignored.reporter);
        defer value.release();
        break :blk protocol.convertToPlatformObject(realm, value.value) orelse return error.NotAPlatformObject;
    };
    const hold = protocol.holdTeardowns(realm);
    defer hold.release();
    protocol.requestGarbageCollection(test_agent.agent());
    try testing.expect(!runtime.instance_lifecycle.isWrapperCollected(first));
}
