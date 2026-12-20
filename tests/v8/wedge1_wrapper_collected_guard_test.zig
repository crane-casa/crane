//! The Debug guard of GitHub #604 (lane wedge1, [rulings wedge1-2, wedge1-5,
//! wedge1-N5]) reads one mark: instance_lifecycle.wrapper_collected, which
//! the V8 adapter's wrapper cache sets in the collection's pause when it
//! takes the wrapper of a non-node instance that lives on - its teardown owed
//! to the agent's safe point. A new wrap of such an instance panics
//! (isolate_templates.checkNotWrappedAgain, over `wrapAgainLoses`), so the
//! test reads the predicate the panic reads instead of making the wrap.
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

test "a collection that takes the wrapper of an instance whose teardown it owes marks it wrapper-collected, and a new wrap of it would lose what the old wrapper carried" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    defer test_agent.close();
    const realm = try openRealm();
    try run(realm, "globalThis.target = new EventTarget(); globalThis.kept = new EventTarget();");
    const dropped = try instanceOf(realm, "target");
    const kept = try instanceOf(realm, "kept");
    const generation = runtime.SlabAllocator.generationOf(dropped);
    try run(realm, "globalThis.target = null;");

    // The teardowns wait: the instance outlives the wrapper the collection
    // takes. It is never wrapped again here - that is the panic.
    const hold = protocol.holdTeardowns(realm);
    defer hold.release();
    try testing.expect(v8.isolate_templates.wrapAgainLoses(dropped) == null);
    protocol.requestGarbageCollection(test_agent.agent());
    protocol.requestGarbageCollection(test_agent.agent());
    try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(dropped));
    try testing.expect(runtime.instance_lifecycle.isWrapperCollected(dropped));
    try testing.expectEqualStrings("its teardown owed", v8.isolate_templates.wrapAgainLoses(dropped).?);
    // The wrapper script still reaches is no collected one, and a wrap of it
    // loses nothing.
    try testing.expect(!runtime.instance_lifecycle.isWrapperCollected(kept));
    try testing.expect(v8.isolate_templates.wrapAgainLoses(kept) == null);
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
