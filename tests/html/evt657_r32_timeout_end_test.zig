//! Lane evt657 round 32 (GitHub #947): the signal of `AbortSignal.timeout()` ends in the same work however many of them wait.
//!
//! A signal that nothing waits for goes with script's last reference (round 24), and its entry leaves its window's map of active
//! timers with it. The entry was looked for from the map's first: a page that gave each of 80,000 requests a signal of its own
//! spent 12,900 instructions of the 29,200 of each of them there.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const taken = 100;

/// None of them is over while the test runs.
const wait_ms = 100_000_000;

/// `taken` signals ended among `others`: the instructions of each.
const Life = struct {
    realm: runtime.Context,
    others: usize,
    /// Which of them goes first.
    newest_first: bool,
    result: anyerror!u64 = error.NotRun,

    fn steps(data: ?*anyopaque) void {
        const self: *Life = @ptrCast(@alignCast(data.?));
        self.result = self.run();
    }

    fn run(self: *Life) !u64 {
        // The static operation is given an object of the realm it runs in.
        const receiver = try interfaces.AbortController.call_constructor(self.realm);
        defer runtime.gc.releaseOwned(receiver);
        const others = try testing.allocator.alloc(*runtime.Instance, self.others);
        defer testing.allocator.free(others);
        for (others) |*one| one.* = try interfaces.AbortSignal.call_static_timeout(receiver, wait_ms);
        defer for (others) |one| runtime.gc.releaseOwned(one);
        try testing.expectEqual(self.others, engine.mainRealmOf(self.realm).objects(.timeout_steps).items.len);
        var cost: u64 = std.math.maxInt(u64);
        for (0..3) |_| {
            var made: [taken]*runtime.Instance = undefined;
            for (&made) |*one| one.* = try interfaces.AbortSignal.call_static_timeout(receiver, wait_ms);
            var counter = try instruction_count.Counter.start();
            defer counter.deinit();
            for (0..taken) |i| runtime.gc.releaseOwned(made[if (self.newest_first) taken - 1 - i else i]);
            cost = @min(cost, counter.read() / taken);
        }
        return cost;
    }
};

test "evt657 r32: the signal of a timeout ends in as many steps with 1,000 others that wait and with 10,000" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    for ([_]bool{ true, false }) |newest_first| {
        var costs: [2]u64 = undefined;
        for ([_]usize{ 1_000, 10_000 }, &costs) |others, *cost| {
            var life: Life = .{ .realm = realm, .others = others, .newest_first = newest_first };
            try engine.runInRealm(realm, Life.steps, &life);
            cost.* = try life.result;
        }
        errdefer std.debug.print("the {s} first: ended in {d} instructions among 1,000, {d} among 10,000\n", .{ if (newest_first) "newest" else "oldest", costs[0], costs[1] });
        try testing.expect(costs[1] < costs[0] * 3 / 2);
    }
    // Every signal's entry left its window's map.
    try testing.expectEqual(0, engine.mainRealmOf(realm).objects(.timeout_steps).items.len);
}
