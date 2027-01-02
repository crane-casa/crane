//! Each dispatch of an event asks for the deferred teardown queue of its target's agent. It took the lock of the registry that the agents of all pages share for that,
//! with a look in their map (GitHub #2691). The realm has it at hand now, until the end of an agent begins whose queue is its host's.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const v8 = @import("v8");
const fixture = @import("evt657_page.zig");

/// How often the agent's record is asked for under the registry's lock while a page dispatches `count` events to an element, and as many to a target of its own.
/// Nobody hears them: the agent of this test has no host state, and a listener's call asks for that under the lock (evt657_agent_record_test.zig), which a Browser's has at hand.
fn lockedFor(page: *fixture.Page, count: usize) !u64 {
    const record = try page.record();
    var buffer: [320]u8 = undefined;
    const source = try std.fmt.bufPrint(&buffer, "{{ const b = document.createElement('b'), target = new EventTarget(); document.body.append(b); " ++
        "for (let i = 0; i < {d}; i++) {{ b.dispatchEvent(new Event('x', {{ bubbles: true }})); target.dispatchEvent(new Event('x')); }} b.remove(); 'ok' }}", .{count});
    const before = record.locked_record_answers.load(.monotonic);
    try fixture.ok(page.realm, source);
    return record.locked_record_answers.load(.monotonic) - before;
}

test "a dispatch takes no lock that the agents of other pages take" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var queue = runtime.gc.DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try fixture.Page.makeWithQueue(.{}, &queue);
    defer page.end();
    _ = try lockedFor(&page, 10);
    const few = try lockedFor(&page, 10);
    const many = try lockedFor(&page, 210);
    errdefer std.debug.print("\n{d} answers under the lock with 10 rounds, {d} with 210\n", .{ few, many });
    try testing.expectEqual(few, many);
}

test "a realm has its agent's queue until the agent's end has begun, and one of the agent's own beyond" {
    for ([_]bool{ true, false }) |hosts| {
        var queue = runtime.gc.DeferredTeardown.init(testing.allocator);
        defer queue.deinit();
        var page = if (hosts) try fixture.Page.makeWithQueue(.{}, &queue) else try fixture.Page.make();
        defer page.end();
        const window: *runtime.Instance = @ptrCast(@alignCast((page.realm.getRealm() orelse return error.NoRealm).global_object orelse return error.NoWindow));
        const answer = engine.deferredTeardownOf(page.agent) orelse return error.NoQueue;
        try testing.expectEqual(hosts, answer == &queue);
        try testing.expectEqual(answer, page.realm.deferred_teardown.?);
        try testing.expectEqual(answer, dom.refcount_teardown.queueOf(window).?);
        const record = try page.record();
        record.ending = true;
        v8.context_manager.queueIsHosts(record);
        defer {
            record.ending = false;
            page.realm.deferred_teardown = answer;
        }
        try testing.expectEqual(if (hosts) null else answer, page.realm.deferred_teardown);
        try testing.expectEqual(engine.deferredTeardownOf(page.agent), dom.refcount_teardown.queueOf(window));
    }
}
