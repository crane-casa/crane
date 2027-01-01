//! The cage budget (GH #422, lane oom422): every agent's V8 heap ceiling is
//! a grant from one budget for the process's one pointer-compression cage,
//! so agents together can never exhaust it - the 4 GiB every isolate of the
//! process shares, which four Browsers each under its own ceiling exhausted,
//! ending the process ("Fatal JavaScript out of memory: CALL_AND_RETRY_LAST";
//! the lane's evidence, both OSes). An agent the budget cannot start is
//! refused; one that cannot grow is the asker, killed as at its own limit
//! (GH #418), and every other agent runs on.
//!
//! The tests run the budget at a small capacity through the test build's
//! hook ([ruling oom422-2]) and restore it: the production budget is 3,824
//! MiB, and filling it would commit 4 GiB.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");

/// The test build's hook (cage_budget.zig): the budget's capacity and how
/// long an agent waits for what the others give back (each with 0 for the
/// production one), what is granted, how many idle agents the production
/// budget holds, the asks and nudges so far, and the agents checked in the
/// middle of their end (memory_limit.uninstall) with how many of them a
/// nudge would have reached.
extern fn crane_test_set_cage_budget_capacity(bytes: usize) usize;
extern fn crane_test_set_cage_budget_wait(ns: u64) u64;
extern fn crane_test_cage_budget_granted() usize;
extern fn crane_test_cage_budget_idle_admission() usize;
extern fn crane_test_cage_budget_asks() usize;
extern fn crane_test_cage_budget_nudges() usize;
extern fn crane_test_cage_budget_ending_checks() usize;
extern fn crane_test_cage_budget_ending_nudgeable() usize;

const mb = 1024 * 1024;
/// An agent's young generation at one growth step past V8's 1 MiB first
/// semispace: two semispaces and a new large-object space of 2 MiB.
const young_grant = 6 * mb;

/// The rule's start, restated (cage_budget.zig shareOfFree): half of what
/// is free while less than an eighth of the budget is granted, an eighth
/// after; the floor is applied by the caller.
fn expectedStart(granted: usize, capacity: usize) usize {
    const divisor: usize = if (granted < capacity / 8) 2 else 8;
    return @min(1400 * mb, (capacity - granted) / divisor);
}

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// What an agent's host heard.
const Heard = struct {
    limit_calls: std.atomic.Value(u32) = .init(0),

    fn exceeded(host: ?*anyopaque, _: *engine.Agent) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        _ = self.limit_calls.fetchAdd(1, .monotonic);
    }
};

const hooks: engine.HostHooks = .{ .scriptExceededMemoryLimit = Heard.exceeded };

/// A script that keeps `megabytes` of flat one-byte strings, 1 MiB each
/// (repeat makes a rope; charCodeAt flattens it), and gives "filled".
fn fillScript(buffer: []u8, megabytes: usize) ![]const u8 {
    return std.fmt.bufPrint(buffer, "globalThis.keep = []; for (let i = 0; i < {d}; i++) {{ const s = String(10000000 + i).repeat(1 << 17); s.charCodeAt(3); keep.push(s); }} 'filled'", .{megabytes});
}

/// An agent with a Window realm on a thread of its own.
const Agent = struct {
    heard: Heard = .{},
    scope: runtime.BrowserScope,
    agent: *engine.Agent,
    realm: runtime.Context,

    fn init(self: *Agent) !void {
        return self.initWithLimit(null);
    }

    fn initWithLimit(self: *Agent, memory_limit: ?usize) !void {
        self.* = .{ .scope = runtime.BrowserScope.init(std.testing.allocator), .agent = undefined, .realm = undefined };
        errdefer self.scope.deinit();
        self.agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .host = &self.heard, .allocator = std.testing.allocator, .memory_limit = memory_limit });
        errdefer engine.destroyAgent(self.agent);
        self.realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = self.agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://oom422.test", .browser_scope = &self.scope, .create_global_object = createGlobal });
    }

    fn deinit(self: *Agent) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.scope.deinit();
    }

    /// `source`'s value as a string, or the error that ended it.
    fn run(self: *Agent, source: []const u8) ![]u8 {
        return engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "oom422.js", null, std.testing.allocator, .{ .report = report });
    }

    /// `source`'s value is the string `expected`.
    fn expect(self: *Agent, expected: []const u8, source: []const u8) !void {
        const got = try self.run(source);
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(expected, got);
    }
};

test "the production budget holds 202 idle agents, past the 200 the ruling asks for" {
    // The first at V8's own ceiling (1400 MiB old, 6 MiB young), half of
    // 3,824 MiB being more; every other idle agent at the floor its nudged
    // collection lowers it to (6 MiB old, 6 MiB young).
    try std.testing.expectEqual(@as(usize, 202), crane_test_cage_budget_idle_admission());
}

test "an agent the budget cannot start is refused with OutOfMemory after the admission's wait, and every grant comes back at its agent's end" {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const before = crane_test_cage_budget_granted();
            // 40 MiB past what is granted. Each agent starts at its share of
            // what is free (`expectedStart`), with its 6 MiB of young
            // generation, until one finds less than the 6 MiB floor and its
            // young generation. These agents run no event loop, so the
            // nudge's collections never come: the admission waits its 2 s
            // and refuses.
            const capacity = before + 40 * mb;
            const previous = crane_test_set_cage_budget_capacity(capacity);
            defer _ = crane_test_set_cage_budget_capacity(previous);
            var agents: [8]*engine.Agent = undefined;
            var made: usize = 0;
            {
                defer while (made > 0) {
                    made -= 1;
                    engine.destroyAgent(agents[made]);
                };
                const refused = while (made < agents.len) : (made += 1) {
                    agents[made] = engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = std.testing.allocator }) catch |err| break err;
                } else return error.NoAgentWasRefused;
                try std.testing.expect(refused == error.OutOfMemory);
                // The starts the rule gives; the refused one took nothing.
                var granted = before;
                var expected_made: usize = 0;
                while (granted + @max(6 * mb, expectedStart(granted, capacity)) + young_grant <= capacity) : (expected_made += 1) {
                    granted += @max(6 * mb, expectedStart(granted, capacity)) + young_grant;
                }
                try std.testing.expect(expected_made >= 1);
                try std.testing.expectEqual(expected_made, made);
                try std.testing.expectEqual(granted, crane_test_cage_budget_granted());
            }
            try std.testing.expectEqual(before, crane_test_cage_budget_granted());
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    try result;
}

test "an agent that rests gives back what it was promised and has no use for, and has more again when it goes on (GitHub #2458)" {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const before = crane_test_cage_budget_granted();
            const previous = crane_test_set_cage_budget_capacity(before + 400 * mb);
            defer _ = crane_test_set_cage_budget_capacity(previous);
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            try std.testing.expectEqual(before + 200 * mb + young_grant, crane_test_cage_budget_granted());
            engine.notifyMemoryPressure(agent.agent, .rests);
            // (The floor and its young generation, or twice a heap that has a page's globals.)
            const rests = crane_test_cage_budget_granted() - before;
            try std.testing.expect(rests >= 6 * mb + young_grant and rests <= 24 * mb + young_grant);
            engine.notifyMemoryPressure(agent.agent, .rests);
            try std.testing.expectEqual(before + rests, crane_test_cage_budget_granted());
            var buffer: [256]u8 = undefined;
            try agent.expect("filled", try fillScript(&buffer, 60));
            try std.testing.expect(crane_test_cage_budget_granted() - before >= 60 * mb);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    try result;
}

test "an agent past its start is granted what the budget holds; one the budget cannot hold is killed - never the process - and the other runs on" {
    const Shared = struct {
        before: usize = 0,
        a_made: std.atomic.Value(bool) = .init(false),
        b_made: std.atomic.Value(bool) = .init(false),
        a_filled: std.atomic.Value(bool) = .init(false),
        b_done: std.atomic.Value(bool) = .init(false),
        a_result: anyerror!void = {},
        b_result: anyerror!void = {},
        b_heard: u32 = 0,

        fn waitFor(flag: *const std.atomic.Value(bool)) void {
            while (!flag.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    const Run = struct {
        /// A starts at an eighth of the 200 MiB (25 MiB), keeps 60 MiB -
        /// granted on the way - and runs script again after B has been
        /// killed.
        fn a(shared: *Shared) void {
            shared.a_result = aSteps(shared);
            shared.a_made.store(true, .release);
            shared.a_filled.store(true, .release);
        }

        fn aSteps(shared: *Shared) !void {
            test_process.start();
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            shared.a_made.store(true, .release);
            Shared.waitFor(&shared.b_made);
            var buffer: [256]u8 = undefined;
            const filled = try agent.run(try fillScript(&buffer, 60));
            defer std.testing.allocator.free(filled);
            try std.testing.expectEqualStrings("filled", filled);
            shared.a_filled.store(true, .release);
            Shared.waitFor(&shared.b_done);
            const kept = try agent.run("keep.length + ':' + keep[59].length");
            defer std.testing.allocator.free(kept);
            try std.testing.expectEqualStrings("60:1048576", kept);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
        }

        /// B starts at an eighth of what A left and would keep 200 MiB: its
        /// asks take the rest of the budget and the overdraft, and the next
        /// gets nothing, so B is the asker the budget cannot hold.
        fn b(shared: *Shared) void {
            shared.b_result = bSteps(shared);
            shared.b_made.store(true, .release);
        }

        fn bSteps(shared: *Shared) !void {
            test_process.start();
            Shared.waitFor(&shared.a_made);
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            shared.b_made.store(true, .release);
            Shared.waitFor(&shared.a_filled);
            var buffer: [256]u8 = undefined;
            if (agent.run(try fillScript(&buffer, 200))) |value| {
                std.testing.allocator.free(value);
                return error.TheBudgetHeldMoreThanItHas;
            } else |_| {}
            shared.b_heard = agent.heard.limit_calls.load(.monotonic);
            // Killed for good: its next script is refused too.
            if (agent.run("1 + 1")) |value| {
                std.testing.allocator.free(value);
                return error.ScriptRanAfterTheKill;
            } else |_| {}
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    var shared: Shared = .{ .before = crane_test_cage_budget_granted() };
    const asks_before = crane_test_cage_budget_asks();
    const previous = crane_test_set_cage_budget_capacity(shared.before + 200 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const a_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.a, .{&shared});
    const b_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.b, .{&shared});
    b_thread.join();
    shared.b_done.store(true, .release);
    a_thread.join();
    try shared.a_result;
    try shared.b_result;
    // B's host heard it once; A's never. B asked at least twice: granted
    // the rest, then refused.
    try std.testing.expectEqual(@as(u32, 1), shared.b_heard);
    try std.testing.expect(crane_test_cage_budget_asks() >= asks_before + 2);
    // Both ended: every grant came back.
    try std.testing.expectEqual(shared.before, crane_test_cage_budget_granted());
}

test "a nudge skips an agent whose end has begun" {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const checks = crane_test_cage_budget_ending_checks();
            const nudgeable = crane_test_cage_budget_ending_nudgeable();
            const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = std.testing.allocator });
            const isolate: *v8.ffi.Isolate = @ptrCast(@alignCast(agent));
            // Live: a nudge reaches it.
            try std.testing.expect(v8.protocol_agents.nudgeable(isolate));
            // Its end checks, in the middle (its end begun, its isolate not
            // yet disposed - memory_limit.uninstall), whether a nudge would
            // still reach it: it would not.
            engine.destroyAgent(agent);
            try std.testing.expectEqual(checks + 1, crane_test_cage_budget_ending_checks());
            try std.testing.expectEqual(nudgeable, crane_test_cage_budget_ending_nudgeable());
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    try result;
}

/// `body` with an agent whose ceiling is a small grant: another agent, idle on a thread of its own, has half of a budget of
/// `capacity` bytes, and an eighth of the rest is what the next one starts with. `memory_limit`: that agent's own limit, null for
/// V8's. The body's second argument is what the budget has granted without its agent.
fn underASmallGrant(capacity: usize, memory_limit: ?usize, comptime body: fn (agent: *Agent, without: usize) anyerror!void) !void {
    const Shared = struct {
        memory_limit: ?usize,
        first_made: std.atomic.Value(bool) = .init(false),
        second_done: std.atomic.Value(bool) = .init(false),
        first_result: anyerror!void = {},
        second_result: anyerror!void = {},

        fn waitFor(flag: *const std.atomic.Value(bool)) void {
            while (!flag.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    const Run = struct {
        fn first(shared: *Shared) void {
            shared.first_result = firstSteps(shared);
            shared.first_made.store(true, .release);
        }

        fn firstSteps(shared: *Shared) !void {
            test_process.start();
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            shared.first_made.store(true, .release);
            Shared.waitFor(&shared.second_done);
        }

        fn second(shared: *Shared) void {
            shared.second_result = secondSteps(shared);
            shared.second_done.store(true, .release);
        }

        fn secondSteps(shared: *Shared) !void {
            test_process.start();
            Shared.waitFor(&shared.first_made);
            const without = crane_test_cage_budget_granted();
            var agent: Agent = undefined;
            try agent.initWithLimit(shared.memory_limit);
            defer agent.deinit();
            try body(&agent, without);
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    const before = crane_test_cage_budget_granted();
    var shared: Shared = .{ .memory_limit = memory_limit };
    const previous = crane_test_set_cage_budget_capacity(before + capacity);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const first_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.first, .{&shared});
    const second_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.second, .{&shared});
    second_thread.join();
    first_thread.join();
    try shared.first_result;
    try shared.second_result;
    try std.testing.expectEqual(before, crane_test_cage_budget_granted());
}

/// One flat text of 120 million characters, 114 MiB, on the page's global object.
const make_piece = "globalThis.piece = '1234567890'.repeat(12e6); piece.charCodeAt(3); String(piece.length)";

test "an agent whose ceiling is a small grant gets a piece larger than all that the ceiling was raised to, and the budget knows of it" {
    // At its ceiling V8 asks once, for a piece whose size it does not say, and with no room for it ends the process (GitHub
    // #1231): twice the ceiling, 24 MiB here at the start, is none for one text of 114 MiB.
    try underASmallGrant(400 * mb, null, struct {
        fn body(agent: *Agent, without: usize) !void {
            const started_with = crane_test_cage_budget_granted() - without;
            try std.testing.expect(started_with < 40 * mb);
            var buffer: [256]u8 = undefined;
            try agent.expect("filled", try fillScript(&buffer, 8));
            try agent.expect("120000000", make_piece);
            // The next collection asks the budget for what the heap has now.
            engine.requestGarbageCollection(agent.agent);
            const held = crane_test_cage_budget_granted() - without;
            std.debug.print("the agent began with {d} MiB of the budget and has {d} MiB with the piece\n", .{ started_with / mb, held / mb });
            try std.testing.expect(held >= (114 + 8) * mb);
            try agent.expect("56", "String(piece.charCodeAt(119999999) + keep.length)");
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
        }
    }.body);
}

test "an agent whose piece is more than its own limit is killed at the next collection" {
    try underASmallGrant(400 * mb, 64 * mb, struct {
        fn body(agent: *Agent, _: usize) !void {
            // (V8 gives a young generation its first large object without asking.)
            try agent.expect("120000000", make_piece);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
            engine.requestGarbageCollection(agent.agent);
            try std.testing.expectEqual(@as(u32, 1), agent.heard.limit_calls.load(.monotonic));
            if (agent.run("1 + 1")) |value| {
                std.testing.allocator.free(value);
                return error.ScriptRanAfterTheKill;
            } else |_| {}
        }
    }.body);
}

/// A Map of two million keeps its entries in a table of 28 MiB, and the next entry in one of 56, for which it needs both for a
/// moment.
const make_map = "globalThis.map = new Map(); for (let i = 0; i < 2100000; i++) map.set(i, i); String(map.size)";

test "an agent that a piece took past its own limit, and that keeps it, is killed by the collections after it" {
    // It has 28 MiB of its 44 when it asks, and the piece is 56.
    try underASmallGrant(400 * mb, 44 * mb, struct {
        fn body(agent: *Agent, _: usize) !void {
            if (agent.run(make_map)) |size| std.testing.allocator.free(size) else |_| {}
            engine.requestGarbageCollection(agent.agent);
            engine.requestGarbageCollection(agent.agent);
            try std.testing.expectEqual(@as(u32, 1), agent.heard.limit_calls.load(.monotonic));
        }
    }.body);
}

test "an agent that a piece took past its own limit has that limit again once the piece is garbage" {
    // Both tables are more than the agent's limit, and the second alone is not.
    const limit = 72;
    try underASmallGrant(400 * mb, limit * mb, struct {
        fn body(agent: *Agent, without: usize) !void {
            try agent.expect("2100000", make_map);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
            {
                // A young collection does not say what of it is garbage: the budget is asked for all of it.
                const isolate: *v8.ffi.Isolate = @ptrCast(@alignCast(agent.agent));
                v8.ffi.v8_Isolate_Enter(isolate);
                defer v8.ffi.v8_Isolate_Exit(isolate);
                v8.ffi.v8_test_Isolate_MinorGC(isolate, 1);
            }
            const with_garbage = crane_test_cage_budget_granted() - without;
            try agent.expect("null", "globalThis.map = null; String(map)");
            engine.requestGarbageCollection(agent.agent);
            const after = crane_test_cage_budget_granted() - without;
            std.debug.print("the agent had {d} MiB of the budget with the garbage and has {d} MiB after it\n", .{ with_garbage / mb, after / mb });
            try std.testing.expect(after <= (limit + 24) * mb);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
            // Its own limit is what ends it, not a higher one that the piece left.
            var buffer: [256]u8 = undefined;
            if (agent.run(try fillScript(&buffer, limit + 40))) |value| {
                std.testing.allocator.free(value);
                return error.TheAgentHadMoreThanItsLimit;
            } else |_| {}
            try std.testing.expectEqual(@as(u32, 1), agent.heard.limit_calls.load(.monotonic));
        }
    }.body);
}

/// `check` on a thread of its own, whose agents it makes.
fn onThread(comptime check: fn () anyerror!void) !void {
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            test_process.start();
            result.* = check();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{&result});
    thread.join();
    try result;
}

/// 200,000 texts and as many closures, all kept, about 15 MB: what takes a young generation to semispaces of 4 MB and more. (V8 soon
/// makes literals that keep surviving in the old one: tests/v8/young_generation_limit_test.zig.)
const survivors = "globalThis.kept = []; for (let i = 0; i < 200000; i++) { const n = kept.length; kept.push('k' + n, () => n); } String(kept.length)";

fn youngOutOfOwnRoom() !void {
    const before = crane_test_cage_budget_granted();
    const previous = crane_test_set_cage_budget_capacity(before + 200 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    var agent: Agent = undefined;
    try agent.init();
    defer agent.deinit();
    // Half of that is its old generation's, and now there is nothing beside what it has.
    const held = crane_test_cage_budget_granted();
    try std.testing.expect(held - before >= 100 * mb);
    _ = crane_test_set_cage_budget_capacity(held);
    try agent.expect("400000", survivors);
    try std.testing.expect(v8.ffi.v8_Isolate_YoungSemispace(@ptrCast(@alignCast(agent.agent))) >= 3 * mb);
    // The growth was its own to pay for.
    try std.testing.expectEqual(held, crane_test_cage_budget_granted());
    try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
    // Its old generation needs that room after all, and is answered out of what the budget has free by then: enough for twice the
    // ceiling, which it asks for, and for the steps that its young generation makes beside it.
    _ = crane_test_set_cage_budget_capacity(held + 200 * mb);
    var buffer: [256]u8 = undefined;
    try agent.expect("filled", try fillScript(&buffer, 100));
    try std.testing.expect(crane_test_cage_budget_granted() > held);
    try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
}

test "a young generation grows into the room that the agent's old one was promised and does not use, and the old one is answered when it needs that again (GitHub #1243)" {
    try onThread(youngOutOfOwnRoom);
}

fn youngOutOfLittleRoom() !void {
    const before = crane_test_cage_budget_granted();
    const previous = crane_test_set_cage_budget_capacity(before + 200 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    var agent: Agent = undefined;
    try agent.init();
    defer agent.deinit();
    // More than half of what its old generation has, so twice the heap leaves nothing, and there is nothing beside what it has.
    var buffer: [256]u8 = undefined;
    try agent.expect("filled", try fillScript(&buffer, 60));
    engine.requestGarbageCollection(agent.agent);
    const held = crane_test_cage_budget_granted();
    try std.testing.expect(held - before <= 110 * mb);
    _ = crane_test_set_cage_budget_capacity(held);
    // About 2 MB that survive: one step of the young generation.
    try agent.expect("60000", "globalThis.kept = []; for (let i = 0; i < 30000; i++) { const n = kept.length; kept.push('k' + n, () => n); } String(kept.length)");
    try std.testing.expect(v8.ffi.v8_Isolate_YoungSemispace(@ptrCast(@alignCast(agent.agent))) >= 3 * mb / 2);
    try std.testing.expectEqual(held, crane_test_cage_budget_granted());
    try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
}

test "a young generation grows although its agent's old one uses more than half of its room, and nobody has to give or to wait (GitHub #1243)" {
    try onThread(youngOutOfLittleRoom);
}

/// How long an agent waits for the others in a test whose others answer, or whose host ends it: a limit to give up at. The two
/// seconds of production can go by on a busy machine before a thread has its turn.
const until_answered_ns = 60 * std.time.ns_per_s;

/// An idle Browser's loop, until `all` agents are done: it answers a nudge with a collection.
fn idleUntil(agent: *Agent, done: *const std.atomic.Value(u32), all: u32) void {
    var answered = crane_test_cage_budget_nudges();
    while (done.load(.acquire) != all) {
        const nudges = crane_test_cage_budget_nudges();
        if (nudges != answered) {
            answered = nudges;
            engine.requestGarbageCollection(agent.agent);
        }
        std.Thread.yield() catch {};
    }
}

test "an agent at its ceiling waits for what an idle one gives back, and is not ended (GitHub #1243)" {
    const Shared = struct {
        idle_made: std.atomic.Value(bool) = .init(false),
        asker_done: std.atomic.Value(u32) = .init(0),
        idle_result: anyerror!void = {},
        asker_result: anyerror!void = {},
    };
    const Run = struct {
        /// The first agent has half of the budget and uses none of it.
        fn idle(shared: *Shared) void {
            shared.idle_result = idleSteps(shared);
            shared.idle_made.store(true, .release);
        }

        fn idleSteps(shared: *Shared) !void {
            test_process.start();
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            shared.idle_made.store(true, .release);
            idleUntil(&agent, &shared.asker_done, 1);
        }

        fn asker(shared: *Shared) void {
            shared.asker_result = askerSteps(shared);
            shared.asker_done.store(1, .release);
        }

        fn askerSteps(shared: *Shared) !void {
            test_process.start();
            while (!shared.idle_made.load(.acquire)) std.Thread.yield() catch {};
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            // An eighth of what the first one left is its start, and nothing is free beside it.
            const held = crane_test_cage_budget_granted();
            _ = crane_test_set_cage_budget_capacity(held);
            var buffer: [256]u8 = undefined;
            try agent.expect("filled", try fillScript(&buffer, 60));
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    const before = crane_test_cage_budget_granted();
    var shared: Shared = .{};
    const previous = crane_test_set_cage_budget_capacity(before + 200 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const previous_wait = crane_test_set_cage_budget_wait(until_answered_ns);
    defer _ = crane_test_set_cage_budget_wait(previous_wait);
    const idle_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.idle, .{&shared});
    const asker_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.asker, .{&shared});
    asker_thread.join();
    idle_thread.join();
    try shared.idle_result;
    try shared.asker_result;
    try std.testing.expectEqual(before, crane_test_cage_budget_granted());
}

/// The most that the young generation of an agent may come to that is made with so many bytes free, in a build that says 96 MB.
fn youngOfAnAgentWith(free: usize) !usize {
    const before = crane_test_cage_budget_granted();
    const previous = crane_test_set_cage_budget_capacity(before + free);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const agent = try v8.protocol_agents.createAgentWithYoungGeneration(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = std.testing.allocator }, 96 * mb);
    defer engine.destroyAgent(agent);
    var limit: usize = 0;
    var used: usize = 0;
    v8.ffi.v8_Isolate_HeapSizeLimit(@ptrCast(@alignCast(agent)), &limit, &used);
    return limit - (crane_test_cage_budget_granted() - before - young_grant);
}

fn fewerFree() !void {
    // Each takes half of what is free for its old generation, 1400 MiB at most.
    try std.testing.expectEqual(96 * mb, try youngOfAnAgentWith(3000 * mb));
    try std.testing.expectEqual(48 * mb, try youngOfAnAgentWith(2000 * mb));
    try std.testing.expectEqual(24 * mb, try youngOfAnAgentWith(1000 * mb));
    try std.testing.expectEqual(24 * mb, try youngOfAnAgentWith(100 * mb));
}

test "where a build lets young generations grow large, the more agents share the process the smaller the next one's may be, never under 24 MB (GitHub #1243)" {
    try onThread(fewerFree);
}

/// Objects made without a pause, 7 MB of them kept at a time: what the young generation and the old one both grow with.
const busy_script = "let kept = []; for (let turn = 0; turn < 300; turn++) { for (let i = 0; i < 4000; i++) kept.push({ i, at: [i, i + 1], name: 'n' + i }); if (kept.length > 80000) kept = kept.slice(40000); } kept = null; 'rested'";

test "busy agents whose budget is soon all promised, and would hold more than twice what they use, all come to their end (GitHub #1243)" {
    const agents = 6;
    const Shared = struct {
        made: std.atomic.Value(u32) = .init(0),
        done: std.atomic.Value(u32) = .init(0),
        results: [agents]anyerror!void = @splat({}),
    };
    const Run = struct {
        fn thread(shared: *Shared, index: usize) void {
            shared.results[index] = steps(shared);
        }

        fn steps(shared: *Shared) !void {
            // Counted whatever comes of it, so that nobody waits for this one.
            var made = false;
            var done = false;
            defer if (!made) {
                _ = shared.made.fetchAdd(1, .acq_rel);
            };
            defer if (!done) {
                _ = shared.done.fetchAdd(1, .acq_rel);
            };
            test_process.start();
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            _ = shared.made.fetchAdd(1, .acq_rel);
            made = true;
            // (One that waits for the others here is as idle as one that is done.)
            idleUntil(&agent, &shared.made, agents);
            try agent.expect("rested", busy_script);
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
            _ = shared.done.fetchAdd(1, .acq_rel);
            done = true;
            idleUntil(&agent, &shared.done, agents);
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    const before = crane_test_cage_budget_granted();
    // The first is promised half of it, and the young generations alone grow to more than a third. Each needs 24 MB for that one, and
    // for its old one twice what it uses, 16 at the most: where V8's own threads have to wait for a processor, garbage lies longer.
    const previous = crane_test_set_cage_budget_capacity(before + 400 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const previous_wait = crane_test_set_cage_budget_wait(until_answered_ns);
    defer _ = crane_test_set_cage_budget_wait(previous_wait);
    var shared: Shared = .{};
    var threads: [agents]std.Thread = undefined;
    for (&threads, 0..) |*thread, i| thread.* = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.thread, .{ &shared, i });
    for (threads) |thread| thread.join();
    for (shared.results) |result| try result;
    try std.testing.expectEqual(before, crane_test_cage_budget_granted());
}

test "an agent that its host ends while it waits for the others' room waits no longer (GitHub #1243)" {
    const Shared = struct {
        idle_made: std.atomic.Value(bool) = .init(false),
        asker: std.atomic.Value(?*engine.Agent) = .init(null),
        /// Its script has come to its end, or it was not made.
        asker_ran: std.atomic.Value(bool) = .init(false),
        /// Its host is done with it, and it may go: until then it stays, whatever became of its script.
        host_done: std.atomic.Value(bool) = .init(false),
        asker_ended: std.atomic.Value(bool) = .init(false),
        idle_result: anyerror!void = {},
        asker_result: anyerror!void = {},

        fn waitFor(flag: *const std.atomic.Value(bool)) void {
            while (!flag.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    const Run = struct {
        /// The first agent has half of the budget, and nobody is there to answer for it, as in a page that a dialog holds.
        fn idle(shared: *Shared) void {
            shared.idle_result = idleSteps(shared);
            shared.idle_made.store(true, .release);
        }

        fn idleSteps(shared: *Shared) !void {
            test_process.start();
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            shared.idle_made.store(true, .release);
            Shared.waitFor(&shared.asker_ended);
        }

        fn asker(shared: *Shared) void {
            shared.asker_result = askerSteps(shared);
            shared.asker_ran.store(true, .release);
            shared.asker_ended.store(true, .release);
        }

        fn askerSteps(shared: *Shared) !void {
            test_process.start();
            Shared.waitFor(&shared.idle_made);
            var agent: Agent = undefined;
            try agent.init();
            defer agent.deinit();
            defer {
                shared.asker_ran.store(true, .release);
                Shared.waitFor(&shared.host_done);
            }
            _ = crane_test_set_cage_budget_capacity(crane_test_cage_budget_granted());
            shared.asker.store(agent.agent, .release);
            var buffer: [256]u8 = undefined;
            if (agent.run(try fillScript(&buffer, 60))) |value| {
                std.testing.allocator.free(value);
                return error.ScriptRanAfterItsHostEndedIt;
            } else |_| {}
            // Its host knows: it did it.
            try std.testing.expectEqual(@as(u32, 0), agent.heard.limit_calls.load(.monotonic));
        }
    };
    if (engine.capabilities.memory_limit == .unsupported) return error.SkipZigTest;
    test_process.start();
    const before = crane_test_cage_budget_granted();
    var shared: Shared = .{};
    const previous = crane_test_set_cage_budget_capacity(before + 200 * mb);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const previous_wait = crane_test_set_cage_budget_wait(until_answered_ns);
    defer _ = crane_test_set_cage_budget_wait(previous_wait);
    const nudges = crane_test_cage_budget_nudges();
    const idle_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.idle, .{&shared});
    const asker_thread = try std.Thread.spawn(.{ .stack_size = 16 * mb }, Run.asker, .{&shared});
    // It has asked, and waits: the others are nudged ten times in each second of that.
    while (crane_test_cage_budget_nudges() < nudges + 2 and !shared.asker_ran.load(.acquire)) std.Thread.yield() catch {};
    const ran_before = shared.asker_ran.load(.acquire);
    if (shared.asker.load(.acquire)) |agent| engine.killAgent(agent);
    const at_its_end = crane_test_cage_budget_nudges();
    shared.host_done.store(true, .release);
    asker_thread.join();
    idle_thread.join();
    try shared.idle_result;
    try shared.asker_result;
    try std.testing.expect(!ran_before);
    try std.testing.expect(crane_test_cage_budget_nudges() <= at_its_end + 2);
    try std.testing.expectEqual(before, crane_test_cage_budget_granted());
}
