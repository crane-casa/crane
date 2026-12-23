//! Browser's pre-agent cleanup must let go of a retired realm's reactions
//! while never following a dead element's pointer. Protocol operations only.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const ce = @import("dom").custom_elements;

fn globalObject(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(testing.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn liveHandles() !i64 {
    if (engine.capabilities.diagnostic_counters == .unsupported) return error.SkipZigTest;
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, "global_handle_bytes")) return counter.value;
    }
    return error.SkipZigTest;
}

/// A hold that counts nothing: the elements here are no nodes.
fn inertRoot(_: void, element: *runtime.Instance) !ce.QueuedElement {
    return .{ .element = element };
}

/// Queue a connectedCallback for an element of `realm` whose memory is gone
/// when this returns: whoever reads it then reads freed memory.
fn enqueueForGoneElement(state: *ce.AgentState, realm: runtime.Context, definition: *ce.Definition) !*runtime.Instance {
    const element = try testing.allocator.create(runtime.Instance);
    defer testing.allocator.destroy(element);
    element.* = .{ .vtable = undefined, .state = undefined, .ctx = realm };
    var reaction = try ce.Reaction.initCallback(testing.allocator, realm, definition, .connected, .none);
    errdefer reaction.deinit();
    _ = try state.enqueue({}, element, realm, reaction, inertRoot);
    return element;
}

fn exercise() !void {
    runtime.initializeRuntime(testing.allocator);
    defer runtime.deinitializeRuntime();
    interfaces.process_hooks.startHooksForTest();
    try engine.initializeEngine(.{});
    var state = ce.AgentState.init(testing.allocator);
    defer state.deinit();
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &.{}, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    defer state.releasePending();
    const parent = try engine.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = testing.allocator,
        .from_snapshot = false,
        .timer = null,
        .create_global_object = globalObject,
    });
    defer engine.destroyWindowRealm(parent, .global_detached);
    const retired = try engine.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = testing.allocator,
        .from_snapshot = false,
        .timer = null,
        .parent = parent,
        .create_global_object = globalObject,
    });
    var ended = false;
    defer if (!ended) engine.destroyWindowRealm(retired, .global_detached);
    const callback_value = try engine.evaluateClassicScript(retired, .{ .utf8 = "(function () { throw new Error('must not run'); })" }, "ce-retired.js", null, .{ .report = report });
    defer callback_value.release();
    engine.destroyWindowRealm(retired, .global_detached);
    ended = true;
    try testing.expect(!retired.hasEngine());

    const definition = try ce.Definition.initTraced(testing.allocator, "ce-retired", "ce-retired", .{ .hold = .{}, .context = null });
    defer definition.deinit();
    definition.lifecycle_callbacks.connectedCallback = .{
        .hold = (engine.BorrowedCallbackFunction{ .function = callback_value.value }).keepTraced().hold,
        .context = retired,
    };

    // This is the state a missed realm-cleanup callback leaves. A reaction
    // that waits counts its definition and makes no handle.
    const baseline = try liveHandles();
    _ = try enqueueForGoneElement(&state, retired, definition);
    try testing.expectEqual(@as(usize, 2), definition.references);
    try testing.expectEqual(baseline, try liveHandles());
    const returned = try engine.retainValue(parent, callback_value.value);
    _ = state.returns.append(retired, returned) catch |err| {
        returned.release();
        return err;
    };
    try testing.expect(try liveHandles() > baseline);
    state.releasePending();
    try testing.expectEqual(baseline, try liveHandles());
    try testing.expectEqual(@as(usize, 1), definition.references);
    // It is idempotent, as AgentHost.deinit follows the pre-agent drop.
    state.releasePending();
    try testing.expectEqual(baseline, try liveHandles());
    try testing.expectEqual(@as(usize, 1), definition.references);

    // An explicitly destroyed clone can free its slot while this realm is
    // still live. Cancelling lets go of its reaction, and what is queued for
    // the scope runs nothing.
    const Never = struct {
        fn invoke(_: void, _: *runtime.Instance, _: *ce.Reaction) void {
            unreachable;
        }
    };
    state.begin();
    for (0..2) |_| {
        const gone = try enqueueForGoneElement(&state, parent, definition);
        try testing.expectEqual(@as(usize, 2), definition.references);
        state.cancelElement(gone);
        state.cancelElement(gone);
        try testing.expectEqual(@as(usize, 1), definition.references);
    }
    state.end({}, Never.invoke);
    try testing.expectEqual(@as(usize, 1), definition.references);
    try testing.expectEqual(baseline, try liveHandles());
}

test "CE cleanup: a retired realm's reactions and returns are let go without touching dead instances" {
    const Run = struct {
        fn run(result: *?anyerror) void {
            exercise() catch |err| {
                result.* = err;
            };
        }
    };
    var result: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&result});
    thread.join();
    if (result) |err| return err;
}
