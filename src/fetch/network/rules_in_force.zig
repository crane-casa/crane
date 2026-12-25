//! The network conditions by URL that are in force in a browser context (CDP's Network.emulateNetworkConditionsByRule, with which
//! `--blockedUrlPattern` and Puppeteer's `blocklist` keep a browser away from an address), for the requests that are nobody's (GitHub #1534).
//!
//! What a page or a worker asks for is held to the rules of its own (http_fetch.networkConditionsOf). Some requests are of neither: the script
//! that a job fetches for a service worker, a report of a violation, what goes on when its page has gone. And a kind of request that is added
//! one day may not say whose it is. Each of them is held to every rule that is in force, wherever it was set: a browser that is kept away from
//! an address does not ask for it because nobody thought of the way there.

const std = @import("std");
const Allocator = std.mem.Allocator;
const request_mod = @import("../internal/request.zig");
const NetworkRule = request_mod.NetworkRule;
const NetworkConditions = request_mod.NetworkConditions;
const OverrideSnapshot = request_mod.OverrideSnapshot;

pub const RulesInForce = struct {
    /// Guards `lists`: a page's thread sets its own, and any thread asks.
    mutex: std.Io.Mutex = .init,
    lists: std.ArrayListUnmanaged(List) = .empty,
    /// Whether there is one: read without the lock, for nearly always there is none.
    any: std.atomic.Value(bool) = .init(false),

    /// Whose they are, a key alone, and a copy of them. OWNED (the context's allocator).
    const List = struct { owner: usize, rules: *OverrideSnapshot };

    /// `owner`'s are these from now on; with none, it has none any more, which cannot fail. `allocator` is the same in each call.
    pub fn set(self: *RulesInForce, allocator: Allocator, owner: usize, rules: []const NetworkRule) Allocator.Error!void {
        const new = try OverrideSnapshot.createWithNetwork(allocator, null, null, &.{}, rules);
        errdefer if (new) |copy| copy.destroy(allocator);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (new != null) try self.lists.ensureUnusedCapacity(allocator, 1);
        for (self.lists.items, 0..) |list, i| if (list.owner == owner) {
            list.rules.destroy(allocator);
            _ = self.lists.swapRemove(i);
            break;
        };
        if (new) |copy| self.lists.appendAssumeCapacity(.{ .owner = owner, .rules = copy });
        self.any.store(self.lists.items.len != 0, .release);
    }

    /// The conditions of `url` for a request that is nobody's: offline where one of those who set rules has it so.
    pub fn conditionsOf(self: *RulesInForce, allocator: Allocator, url: []const u8) Allocator.Error!NetworkConditions {
        if (!self.any.load(.acquire)) return .{};
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.lists.items) |list| {
            const conditions = try request_mod.resolveNetworkConditions(allocator, list.rules.network_rules, url);
            if (conditions.offline) return conditions;
        }
        return .{};
    }

    pub fn deinit(self: *RulesInForce, allocator: Allocator) void {
        for (self.lists.items) |list| list.rules.destroy(allocator);
        self.lists.deinit(allocator);
        self.* = .{};
    }
};

test "a request that is nobody's is held to the rules of everyone who has set some, for as long as they have" {
    const allocator = std.testing.allocator;
    var rules: RulesInForce = .{};
    defer rules.deinit(allocator);
    try std.testing.expectEqual(NetworkConditions{}, try rules.conditionsOf(allocator, "http://a.test/"));
    // A rule without a pattern is for every address.
    const slow = [_]NetworkRule{.{ .conditions = .{ .latency_ms = 100 } }};
    const offline = [_]NetworkRule{.{ .conditions = .{ .offline = true } }};
    try rules.set(allocator, 1, &slow);
    try std.testing.expect(!(try rules.conditionsOf(allocator, "http://a.test/")).offline);
    try rules.set(allocator, 2, &offline);
    try std.testing.expect((try rules.conditionsOf(allocator, "http://a.test/")).offline);
    // The second one's are others now, and then the first one's.
    try rules.set(allocator, 2, &slow);
    try std.testing.expect(!(try rules.conditionsOf(allocator, "http://a.test/")).offline);
    try rules.set(allocator, 1, &offline);
    try std.testing.expect((try rules.conditionsOf(allocator, "http://a.test/")).offline);
    try rules.set(allocator, 1, &.{});
    try rules.set(allocator, 2, &.{});
    try std.testing.expect(!rules.any.load(.acquire));
}
