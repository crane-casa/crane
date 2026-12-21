//! Lane evt657 (GitHub #657, #665): the adapter's accessors of an agent's
//! state - its realms, its open "prepare to run script"s, its deferred
//! teardown queue, its worlds, caches, modules and worker realms - find the
//! agent's record on the isolate's own storage on the thread that has the
//! isolate entered (protocol_agents.fastRecordOf), as callbackRecordOf
//! already did, and take the registry's lock only anywhere else. Every one
//! of them ran on each listener call - realmsOf alone through each
//! context_manager.get - and took the lock and a hash lookup every time:
//! about 650 of a listener call's 8,300 instructions (linux-2, main
//! 081f928ea).
//!
//! The agent's Window realms too (windowRealmsOf), which every callback call
//! asked twice through protocol_realms - its realm's refusal check - with
//! recordOf, under the lock: the locked answers count recordOf's.
//!
//! The fast answer only skips the lock, so the tests count that it engaged
//! - and where it must not (docs/lessons/testing-a-fast-reject-that-only-
//! skips-work-needs-a-test-that-it-engaged.md): ReadPathCounts.
//! record_fast_answers and AgentRecord.locked_record_answers, Debug builds'.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const Counts = struct { fast: u64, locked: u64 };

fn counts(page: *fixture.Page) !Counts {
    const record = try page.record();
    return .{ .fast = record.read_path_counts.record_fast_answers, .locked = record.locked_record_answers.load(.monotonic) };
}

/// The counts `source` moved.
fn moved(page: *fixture.Page, source: []const u8) !Counts {
    const before = try counts(page);
    try fixture.ok(page.realm, source);
    const after = try counts(page);
    return .{ .fast = after.fast - before.fast, .locked = after.locked - before.locked };
}

test "evt657: a listener call finds its agent's record with no registry lock on the agent's thread" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.target = document.body.appendChild(document.createElement('div'));
        \\globalThis.calls = 0;
        \\target.addEventListener('ping', () => { calls++; });
        \\globalThis.ping = new Event('ping');
        \\globalThis.dispatchN = (n) => { for (let i = 0; i < n; i++) target.dispatchEvent(ping); return 'ok'; };
        \\'ok'
    );
    // The same script with no dispatch, then with 50: what the dispatches
    // add is their own.
    const none = try moved(&page, "dispatchN(0)");
    const fifty = try moved(&page, "dispatchN(50)");
    try fixture.expect(page.realm, "String(calls)", "50");
    // At most one locked answer a listener call - and that one is this
    // test's: its agent was made with no host state, so the listener's Long
    // Animation Frames entry point asks the registry for it
    // (dom.agent_hosts.ofOwnAgent from script_timing.agentScriptsOf), where a
    // Browser's realm answers from the host state it cached (runtime.
    // ContextData.host_state). At main 081f928ea a call took three: the two
    // Window-realm lookups of its realm's refusal check (protocol_realms.
    // isDetached, isAttachedFrame) and that one.
    try testing.expect(fifty.locked - none.locked <= 50);
    // The rest were answered on the isolate.
    try testing.expect(fifty.fast >= none.fast + 50);
}

test "evt657: the agent's Window realms are found on the isolate on its thread" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = try counts(&page);
    try testing.expect(v8.protocol_agents.windowRealmsOf(isolate) != null);
    const after = try counts(&page);
    try testing.expectEqual(before.fast + 1, after.fast);
    try testing.expectEqual(before.locked, after.locked);
}

test "evt657: a thread that has not entered the isolate finds the agent's record in the registry" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = try counts(&page);
    const Lookup = struct {
        found: bool = false,
        fn run(self: *@This(), on: *ffi.Isolate) void {
            // The isolate is the test thread's: not current here.
            self.found = v8.protocol_agents.realmsOf(on) != null and v8.protocol_agents.windowRealmsOf(on) != null;
        }
    };
    var lookup: Lookup = .{};
    const thread = try std.Thread.spawn(.{}, Lookup.run, .{ &lookup, isolate });
    thread.join();
    try testing.expect(lookup.found);
    const after = try counts(&page);
    try testing.expectEqual(before.locked + 2, after.locked);
    try testing.expectEqual(before.fast, after.fast);
}

test "evt657: the agent's thread answers the same record either way" {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const record = try page.record();
    // Every accessor answers this agent's own state, as the registry has it.
    try testing.expectEqual(&record.realms, v8.protocol_agents.realmsOf(isolate).?);
    try testing.expectEqual(&record.prepared_scripts, v8.protocol_agents.preparedScriptsOf(isolate).?);
    try testing.expectEqual(&record.worlds, v8.protocol_agents.worldsOf(isolate).?);
    try testing.expectEqual(&record.caches, v8.protocol_agents.cachesOf(isolate).?);
    try testing.expectEqual(&record.modules, v8.protocol_agents.modulesOf(isolate).?);
    try testing.expectEqual(&record.worker_realms, v8.protocol_agents.workerRealmsOf(isolate).?);
    try testing.expectEqual(&record.ending_window_realms, v8.protocol_agents.endingWindowRealmsOf(isolate).?);
    try testing.expectEqual(record.deferred_teardown, v8.protocol_agents.deferredTeardownOf(isolate));
    try testing.expectEqual(&record.window_realms, v8.protocol_agents.windowRealmsOf(isolate).?);
    try testing.expectEqual(record, v8.protocol_agents.recordOf(isolate).?);
}
