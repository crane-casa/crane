//! Very many requests at once (GitHub #2073): what a turn of the agent's loop and of the network thread looks at does not grow with how many wait, and which of them goes next is
//! what their priorities say.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const network = fetch.network;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const AgentFetches = fetch.algorithms.AgentFetches;
const InternalRequest = fetch.internal.InternalRequest;
const TurnstileServer = @import("turnstile_server.zig").TurnstileServer;
const Rig = @import("page_network_rig").Rig;
const kit = @import("kit_curl_share");
const http2 = @import("platform_options").http2;
const h2 = @import("net2_h2_server.zig");

/// How many of them have had their answer, whole.
const Tally = struct {
    done: usize = 0,
    failed: usize = 0,

    fn client(self: *Tally) AsyncFetch.Client {
        return .{ .context = self, .done = hear, .alive = isAlive, .gone = gone };
    }

    fn hear(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Tally = @ptrCast(@alignCast(context));
        self.done += 1;
        var result = outcome catch {
            self.failed += 1;
            return;
        };
        defer result.deinit();
        if (result.response.status != 200) self.failed += 1;
    }

    fn isAlive(_: *anyopaque) bool {
        return true;
    }

    fn gone(_: *anyopaque) void {}
};

const Looks = struct {
    /// Of its fetches, by the agent.
    agent: f64,
    /// Of its transfers, by the network thread.
    thread: f64,

    fn of(fetches: *const AgentFetches, thread: *const network.scheduler.NetworkThread, count: u32) Looks {
        const each: f64 = @floatFromInt(count);
        return .{ .agent = @as(f64, @floatFromInt(fetches.looks.load(.acquire))) / each, .thread = @as(f64, @floatFromInt(thread.looks.load(.acquire))) / each };
    }
};

fn askFor(fetches: *AgentFetches, context: *network.NetworkContext, tally: *Tally, url: []const u8) !void {
    const request = try InternalRequest.init(testing.allocator, url);
    request.network = context;
    _ = try AsyncFetch.start(testing.allocator, request, .{}, fetches, tally.client());
}

/// How many entries of their lists the agent and the network thread each looked at for one of `count` requests that began at once and were answered one by one, so that each answer had
/// a turn of its own; the page in a process of its own, or not.
fn looksForEach(count: u32, comptime has_process: bool) !Looks {
    try network.globalInit();
    defer network.globalCleanup();
    var server: TurnstileServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    var own: network.NetworkContext = .init(testing.allocator);
    defer own.deinit();
    if (has_process) try rig.init(.{});
    defer if (has_process) rig.deinit();
    var fetches: AgentFetches = .init(testing.allocator);
    defer fetches.deinit();
    // (A Browser's: no document of it ends here.)
    const owners: std.atomic.Value(u64) = .init(1);
    fetches.owners = &owners;
    var tally: Tally = .{};
    for (0..count) |i| {
        var buffer: [64]u8 = undefined;
        try askFor(&fetches, if (has_process) &rig.page else &own, &tally, try server.url(&buffer, @intCast(i)));
    }
    for (0..count) |i| {
        try server.awaitArrivals(@min(count, i + network.network_context.max_connections_per_host));
        server.letOneThrough();
        const deadline = give_up.Deadline.default();
        while (tally.done == i or fetches.inFlight() != count - i - 1) {
            try deadline.check("an answer");
            if (!fetches.pump()) clock.sleep(std.time.ns_per_ms / 10);
        }
    }
    try testing.expectEqual(0, tally.failed);
    return .of(&fetches, (if (has_process) &rig.browser else &own).networkThread().?, count);
}

/// The same over HTTP/2: the server takes 30 at a time and answers in no order.
fn looksOverHttp2(count: u32) !Looks {
    try network.globalInit();
    defer network.globalCleanup();
    const server = try h2.Server.start(testing.allocator, .{ .at_random = count, .max_streams = 30 });
    defer server.deinit();
    var context: network.NetworkContext = .init(testing.allocator);
    defer context.deinit();
    try context.configure(.{ .ca_bundle_path = h2.root_pem });
    var fetches: AgentFetches = .init(testing.allocator);
    defer fetches.deinit();
    const owners: std.atomic.Value(u64) = .init(1);
    fetches.owners = &owners;
    var tally: Tally = .{};
    var buffer: [64]u8 = undefined;
    for (0..count) |_| try askFor(&fetches, &context, &tally, try server.url(&buffer, "/one"));
    const deadline = give_up.Deadline.default();
    while (fetches.inFlight() != 0) {
        try deadline.check("the answers");
        if (!fetches.pump()) clock.sleep(std.time.ns_per_ms / 10);
    }
    try testing.expectEqual(0, tally.failed);
    try testing.expectEqual(count, tally.done);
    return .of(&fetches, context.networkThread().?, count);
}

/// (Twice as many, and a few: how many turns the same answers come in is the host's. Whoever goes through all that wait looks five times as often.)
fn expectAsFew(few: Looks, many: Looks) !void {
    if (many.agent <= few.agent * 2 + 8 and many.thread <= few.thread * 2 + 8) return;
    std.debug.print("looks for each of 200 requests and of 1000: the agent {d:.1} and {d:.1}, the network thread {d:.1} and {d:.1}\n", .{ few.agent, many.agent, few.thread, many.thread });
    return error.GrowsWithTheirNumber;
}

test "a turn looks at no more of them among a thousand requests than among two hundred" {
    try expectAsFew(try looksForEach(200, false), try looksForEach(1000, false));
}

test "a turn looks at no more of them among a thousand requests of a page in a process of its own" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    try expectAsFew(try looksForEach(200, true), try looksForEach(1000, true));
}

test "a turn looks at no more of them among a thousand requests that wait for a stream" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    try expectAsFew(try looksOverHttp2(200), try looksOverHttp2(1000));
}

test "of requests that wait for one host the most urgent goes next, the oldest of its kind, and none waits for ever" {
    try network.globalInit();
    defer network.globalCleanup();
    var server: TurnstileServer = undefined;
    try server.start();
    defer server.stop();
    var context: network.NetworkContext = .init(testing.allocator);
    defer context.deinit();
    var scheduler: network.NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    const route = context.routeFor("");
    const held = network.network_context.max_connections_per_host;
    // Six that take every connection, and then some of each urgency by turns.
    const urgencies = [_]u3{ 3, 3, 1, 3, 0, 1, 4 };
    const count = held + 56;
    var ended: u32 = 0;
    const End = struct {
        fn hear(data: ?*anyopaque, result: network.NetworkError!network.NetworkResponse) void {
            const number: *u32 = @ptrCast(@alignCast(data.?));
            number.* += 1;
            var response = result catch return;
            response.deinit();
        }
    };
    for (0..count) |i| {
        var buffer: [64]u8 = undefined;
        const request: network.NetworkRequest = .{
            .url = try server.url(&buffer, @intCast(i)),
            .method = "GET",
            .headers = &.{},
            .body = null,
            .priority = .{ .urgency = if (i < held) 3 else urgencies[(i - held) % urgencies.len] },
        };
        _ = try scheduler.start(testing.allocator, &request, &route, End.hear, &ended);
        // The first ones in their order too.
        if (i < held) try server.awaitArrivals(@intCast(i + 1));
    }
    for (0..count) |i| {
        try server.awaitArrivals(@min(count, @as(u32, @intCast(i)) + held));
        server.letOneThrough();
        const deadline = give_up.Deadline.default();
        while (ended == i) {
            try deadline.check("an answer");
            if (!scheduler.pump()) clock.sleep(std.time.ns_per_ms / 10);
        }
    }
    // What ConnectionSlots says: the most urgent, the oldest of those; but once six younger ones have gone before the oldest of all, that one.
    var expected: std.ArrayList(u32) = .empty;
    defer expected.deinit(testing.allocator);
    var waiting: std.ArrayList(u32) = .empty;
    defer waiting.deinit(testing.allocator);
    for (0..count) |i| try (if (i < held) &expected else &waiting).append(testing.allocator, @intCast(i));
    var passes: usize = 0;
    while (waiting.items.len != 0) {
        var next: usize = 0;
        for (waiting.items, 0..) |number, at| {
            if (urgencies[(number - held) % urgencies.len] < urgencies[(waiting.items[next] - held) % urgencies.len]) next = at;
        }
        if (passes == 6) next = 0;
        passes = if (next == 0) 0 else passes + 1;
        try expected.append(testing.allocator, waiting.orderedRemove(next));
    }
    try testing.expectEqualSlices(u32, expected.items, server.arrivals.items);
}
