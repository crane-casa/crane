//! The end of an agent whose host hears its promise jobs' exceptions (GitHub
//! #753) collects no more than the end of any other.
//!
//! V8 keeps its message listener's address in a Foreign, whose entry holds a
//! segment of the isolate's external pointer table: 8,192 entries, swept by
//! every full collection. An agent's end makes eight of those, so a worker's
//! whole life cost 1.09 million instructions more - 7.7% of a worker started
//! and stopped - for a listener that hears nothing any more by then. The
//! agent's end takes the listener off first, with its other hooks.
//!
//! V8 prints an exception nobody hears to standard output, where a page's
//! dump goes. It prints for a list of listeners with no place in it, and a
//! listener that is taken off leaves its place, empty: the second test pins
//! that, with an agent that never had one as its control.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const test_process = @import("test_process.zig");
const instruction_count = @import("instruction_count");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

const Heard = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, _: runtime.Context, _: *const engine.ErrorInfo) void {
        const self: *Heard = @ptrCast(@alignCast(host.?));
        self.count += 1;
    }
};

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluate(realm: runtime.Context, source: []const u8) !void {
    const held = try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "evt657-r8.js", null, .{ .report = ignore });
    held.release();
}

const hearing: engine.HostHooks = .{ .reportPromiseJobException = Heard.report };
const deaf: engine.HostHooks = .{};

/// An agent and one realm of its, which has run a script.
const Agent = struct {
    heard: Heard = .{},
    agent: *engine.Agent = undefined,
    realm: runtime.Context = undefined,

    fn begin(self: *Agent, hooks: *const engine.HostHooks) !void {
        self.* = .{};
        self.agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = hooks, .host = &self.heard, .allocator = testing.allocator });
        errdefer engine.destroyAgent(self.agent);
        self.realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = self.agent, .allocator = testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://evt657-r8.test", .create_global_object = createGlobal });
        errdefer engine.destroyWindowRealm(self.realm, .global_detached);
        try evaluate(self.realm, "globalThis.kept = [1, 2, 3].map((n) => ({ n }));");
    }

    fn endRealm(self: *Agent) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
    }
};

/// `body` on a thread of its own, in a process an engine test needs.
fn onThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        fn thread(result: *anyerror!void) void {
            result.* = check();
        }

        fn check() !void {
            test_process.start();
            const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
            defer own_runtime.end();
            interfaces.process_hooks.startHooksForTest();
            try body();
        }
    };
    var result: anyerror!void = {};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&result});
    thread.join();
    try result;
}

/// The instructions an agent with `hooks` ends in.
fn endOf(hooks: *const engine.HostHooks) !u64 {
    var agent: Agent = undefined;
    try agent.begin(hooks);
    agent.endRealm();
    var counter = instruction_count.Counter.start() catch |err| {
        engine.destroyAgent(agent.agent);
        return err;
    };
    defer counter.deinit();
    engine.destroyAgent(agent.agent);
    return counter.read();
}

test "an agent whose host hears promise jobs' exceptions ends for what any other agent ends for" {
    try onThread(struct {
        fn body() anyerror!void {
            // The least of seven: what other threads of V8's do for a
            // collection only adds to a count.
            var with: u64 = std.math.maxInt(u64);
            var without: u64 = std.math.maxInt(u64);
            for (0..7) |_| {
                with = @min(with, try endOf(&hearing));
                without = @min(without, try endOf(&deaf));
            }
            // One sweep of the segment is about 120,000 instructions, and the
            // end's first collection makes one to let it go: eight are
            // 960,000.
            const more = with -| without;
            testing.expect(more < instruction_count.budget(480_000)) catch |err| {
                std.debug.print("the end takes {d} instructions with the hook and {d} without: {d} more\n", .{ with, without, more });
                return err;
            };
        }
    }.body);
}

extern fn fflush(stream: ?*anyopaque) c_int;

/// What `source`, run in `realm`, makes the process print to its standard
/// output.
fn printedBy(realm: runtime.Context, source: []const u8, buffer: []u8) ![]const u8 {
    var ends: [2]c_int = undefined;
    if (std.c.pipe(&ends) != 0) return error.PipeFailed;
    defer _ = std.c.close(ends[0]);
    {
        _ = fflush(null);
        const saved = std.c.dup(1);
        defer _ = std.c.close(saved);
        _ = std.c.dup2(ends[1], 1);
        _ = std.c.close(ends[1]);
        defer _ = std.c.dup2(saved, 1);
        defer _ = fflush(null);
        try evaluate(realm, source);
    }
    const n = std.c.read(ends[0], buffer.ptr, buffer.len);
    return buffer[0..@intCast(@max(n, 0))];
}

/// A promise job that ends with an exception: its capability's reject
/// function throws.
const throwing_job =
    \\{ const p = Promise.resolve(1);
    \\p.constructor = { [Symbol.species]: class { constructor(x) { x(() => {}, () => { throw new Error('nobody hears'); }); } } };
    \\p.then(() => { throw 'the handler'; }); }
;

test "a promise job's exception is neither heard nor printed once the listener is taken off" {
    try onThread(struct {
        fn body() anyerror!void {
            var buffer: [1024]u8 = undefined;
            {
                // Never one: V8 prints it.
                var agent: Agent = undefined;
                try agent.begin(&deaf);
                defer engine.destroyAgent(agent.agent);
                defer agent.endRealm();
                const printed = try printedBy(agent.realm, throwing_job, &buffer);
                try testing.expect(std.mem.indexOf(u8, printed, "nobody hears") != null);
            }
            var agent: Agent = undefined;
            try agent.begin(&hearing);
            defer engine.destroyAgent(agent.agent);
            defer agent.endRealm();
            try testing.expectEqualStrings("", try printedBy(agent.realm, throwing_job, &buffer));
            try testing.expectEqual(@as(usize, 1), agent.heard.count);
            ffi.v8_Isolate_RemoveProtocolPromiseJobExceptionListener(@ptrCast(@alignCast(agent.agent)));
            try testing.expectEqualStrings("", try printedBy(agent.realm, throwing_job, &buffer));
            try testing.expectEqual(@as(usize, 1), agent.heard.count);
        }
    }.body);
}
