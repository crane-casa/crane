//! A read of a property is compiled for each shape of object it meets, up to
//! the limit Crane gives V8 (`--max-valid-polymorphic-map-count`,
//! src/runtime/engines/v8/snapshot_loader.zig): ten, V8's own being four. Past
//! it the read is a call that looks the property up in a table. Every kind of
//! element is a shape of its own, so a walk of a page is past four at once
//! (lane bind621, GitHub #621).
//!
//! V8 does not say what its flags are, so the test reads the flag by its
//! effect, and the effect is work: the instructions of one read in optimized
//! code. A getter of a class, on objects of eight classes in turn: 36
//! instructions a read with ten, 198 with four, and 19 for one class (V8
//! 15.7.112.43, x86-64).

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const instruction_count = @import("instruction_count");

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const no_hooks: protocol.HostHooks = .{};

/// A script error fails the test through the answer it leaves (the empty string), not here.
fn reportNothing(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
    _ = host;
    std.debug.print("reported: {s}\n", .{info.message});
}

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .create_global_object = WindowHost.createGlobalObject,
        });
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, std.testing.allocator, .{ .report = reportNothing });
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(expected, got);
    }
};

/// How many reads one count is taken over: a script's own start is nothing beside them.
const reads = 200_000;
/// How many counts a loop is given to be compiled in: the compiler works on threads of its own.
const patience = 400;

/// What one read of `loop` takes once it is compiled as well as V8 compiles it: the least of the counts, looked for until it is
/// `enough` or patience is at its end.
fn leastPerRead(page: Page, loop: []const u8, enough: u64) !u64 {
    var source: [128]u8 = undefined;
    const call = try std.fmt.bufPrint(&source, "String({s}({d}))", .{ loop, reads });
    var answer: [16]u8 = undefined;
    const expected = try std.fmt.bufPrint(&answer, "{d}", .{reads});
    var least: u64 = std.math.maxInt(u64);
    for (0..patience) |_| {
        least = @min(least, try instruction_count.of(Page.expect, .{ page, call, expected }) / reads);
        if (least <= enough) break;
    }
    return least;
}

test "a read that meets eight shapes of object is compiled for each of them (--max-valid-polymorphic-map-count)" {
    const page = try Page.open();
    defer page.close();
    // Two loops of functions of their own, so that neither read meets the other's objects.
    try page.expect(
        \\const loopOver = (kinds) => {
        \\  const classes = Array.from({ length: kinds }, (_, i) => new Function(`return class { get x() { return ${i + 1} - ${i}; } }`)());
        \\  const objects = Array.from({ length: 8 }, (_, i) => new classes[i % kinds]());
        \\  const read = new Function('objects', 'times', 'let k = 0; for (let i = 0; i < times; i++) k += objects[i & 7].x; return k;');
        \\  return (times) => read(objects, times);
        \\};
        \\globalThis.one = loopOver(1);
        \\globalThis.eight = loopOver(8);
        \\'ok'
    , "ok");
    const of_one = try leastPerRead(page, "one", 24);
    const bar = 4 * of_one;
    const of_eight = try leastPerRead(page, "eight", bar);
    if (of_eight > bar) {
        std.debug.print("a read of eight classes takes {d} instructions, a read of one class {d}\n", .{ of_eight, of_one });
        return error.NotCompiledForEachShape;
    }
}
