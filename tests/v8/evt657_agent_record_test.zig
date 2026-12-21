//! Lane evt657 (GitHub #657, #665): a callback call finds its agent's state
//! with no registry lock on the thread that has the isolate entered. At main
//! 081f928ea each listener call took the lock four to six times - about 650
//! of its 8,300 instructions (linux-2) - two of them in its realm's refusal
//! check, which asked recordOf for the agent's Window realms. The one call
//! into V8 reads the realm and its refusal through the record in hand
//! (protocol_callbacks.invokeDirect), the generic path's refusal through
//! windowRealmsOf (fastRecordOf on the isolate's thread, the registry
//! anywhere else). The pure-Zig accessors (realmsOf and the rest) and recordOf
//! stay locked: the src/dom module's tests link them with no V8, and
//! fastRecordOf calls V8. The locked answers count every one of them.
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
        \\globalThis.calls = 0;
        \\globalThis.one = document.body.appendChild(document.createElement('div'));
        \\globalThis.four = document.body.appendChild(document.createElement('div'));
        \\one.addEventListener('ping', () => { calls++; });
        \\for (let i = 0; i < 4; i++) four.addEventListener('ping', () => { calls++; });
        \\globalThis.ping = new Event('ping');
        \\globalThis.dispatchN = (target, n) => { for (let i = 0; i < n; i++) target.dispatchEvent(ping); return 'ok'; };
        \\'ok'
    );
    // The same dispatches to a target with one listener and to one with
    // four: what the 150 more listener calls take is their own.
    const with_one = try moved(&page, "dispatchN(one, 50)");
    const with_four = try moved(&page, "dispatchN(four, 50)");
    try fixture.expect(page.realm, "String(calls)", "250");
    // At main 081f928ea a listener call took the lock for its realm's
    // refusal check (protocol_realms.isDetached and isAttachedFrame asked
    // recordOf for the agent's Window realms), for its clean up's "is a
    // script prepared?" (preparedScriptsOf) and for each context_manager
    // lookup of a realm. None of those is left. Two locked answers a call are
    // this test's own: its agent was made with no host state, so each of the
    // call's two Long Animation Frames entry points (DOM inner invoke step
    // 2.12's and the user callback's) asks the registry for it
    // (dom.agent_hosts.ofOwnAgent), where a Browser's realm answers from the
    // host state it cached (runtime.ContextData.host_state).
    const per_call = (with_four.locked - with_one.locked) / 150;
    testing.expect(per_call <= 2) catch |err| {
        std.debug.print("locked answers: {d} for 50 dispatches to one listener, {d} to four\n", .{ with_one.locked, with_four.locked });
        return err;
    };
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
