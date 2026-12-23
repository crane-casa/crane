//! GitHub #892 (lane evt657): a MessageChannel takes the same whatever ports the page has already, from `new` to its end.
//!
//! A realm keeps a list of its ports, which its document's destruction reaches them by, and each port that went was searched for
//! in it from the first: 541,000 instructions for each channel of a page that made 40,000 of them, where Chrome 160 takes 16,800
//! for one whatever the number. The same list holds a page's fetches, its sockets and its workers.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const taken = 100;

/// `taken` channels made and ended among `others`: the instructions of each.
const Life = struct {
    realm: runtime.Context,
    others: usize,
    /// Which of them goes first.
    newest_first: bool,
    result: anyerror!Cost = error.NotRun,

    const Cost = struct { made: u64, ended: u64 };

    fn steps(data: ?*anyopaque) void {
        const self: *Life = @ptrCast(@alignCast(data.?));
        self.result = self.run();
    }

    fn run(self: *Life) !Cost {
        const others = try testing.allocator.alloc(*runtime.Instance, self.others);
        defer testing.allocator.free(others);
        for (others) |*one| one.* = try interfaces.MessageChannel.call_constructor(self.realm);
        defer for (others) |one| runtime.gc.releaseOwned(one);
        var cost: Cost = .{ .made = std.math.maxInt(u64), .ended = std.math.maxInt(u64) };
        for (0..3) |_| {
            var made: [taken]*runtime.Instance = undefined;
            var counter = try instruction_count.Counter.start();
            defer counter.deinit();
            for (&made) |*one| one.* = try interfaces.MessageChannel.call_constructor(self.realm);
            const at = counter.read();
            for (0..taken) |i| runtime.gc.releaseOwned(made[if (self.newest_first) taken - 1 - i else i]);
            cost.made = @min(cost.made, at / taken);
            cost.ended = @min(cost.ended, (counter.read() - at) / taken);
        }
        return cost;
    }
};

test "evt657 r14: a channel is made and ends in as many steps with 1,000 others and with 10,000" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    for ([_]bool{ true, false }) |newest_first| {
        var costs: [2]Life.Cost = undefined;
        for ([_]usize{ 1_000, 10_000 }, &costs) |others, *cost| {
            var life: Life = .{ .realm = realm, .others = others, .newest_first = newest_first };
            try engine.runInRealm(realm, Life.steps, &life);
            cost.* = try life.result;
        }
        errdefer std.debug.print("the {s} first: made in {d} and ended in {d} instructions among 1,000, {d} and {d} among 10,000\n", .{
            if (newest_first) "newest" else "oldest", costs[0].made, costs[0].ended, costs[1].made, costs[1].ended,
        });
        try testing.expect(costs[1].made < costs[0].made * 3 / 2);
        try testing.expect(costs[1].ended < costs[0].ended * 3 / 2);
    }
    // Every port of every channel left the realm's list.
    try testing.expectEqual(0, realm.objects(.message_ports).items.len);
}
