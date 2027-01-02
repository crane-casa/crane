//! What a Browser keeps of its connections (GitHub #1681;
//! NetworkContext.keeping, NetworkContext.tidy).
//!
//! curl keeps four connections for each transfer that runs as another one
//! ends, unless it is told a number: so at the end of a page's burst it closed
//! all but four, one with each transfer that ended, and the next burst made
//! them anew, three round trips each. Chrome, Firefox and Safari find them
//! again.
//!
//! What a Browser keeps has its limits: a number, and a time, after which a
//! Browser at rest has none, nor their memory. The tests give it small ones,
//! and wait for what the server sees.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const network = fetch.network;
const kit = @import("kit_curl_share");
const setup_file = @import("refused_upload_setup.zig");
const Outcome = setup_file.Outcome;
const Page = setup_file.Page;
const h2_server = setup_file.server_file;
const give_up = @import("give_up");
const clock = @import("clock");
const KeepAliveServer = @import("keep_alive_server.zig").KeepAliveServer;

/// A Browser's network, and a page of it.
const Browser = struct {
    context: network.NetworkContext,
    page: Page,

    fn init(self: *Browser, keeping: network.network_context.Keeping) !void {
        try network.globalInit();
        self.context = network.NetworkContext.init(testing.allocator);
        self.context.keeping = keeping;
        self.page = Page.init(testing.allocator);
    }

    fn deinit(self: *Browser) void {
        self.page.deinit();
        self.context.deinit();
        network.globalCleanup();
    }

    fn ask(self: *Browser, url: []const u8, version: network.HttpVersion, outcome: *Outcome) !void {
        const request: network.NetworkRequest = .{
            .url = url,
            .method = "GET",
            .headers = &.{},
            .body = null,
            .http_version = version,
            .priority = .{},
        };
        _ = try self.page.start(testing.allocator, &request, &.{ .network = &self.context, .cert_options = self.context.certOptions() }, Outcome.record, outcome);
    }

    /// The page takes what arrives until `reached`.
    fn until(self: *Browser, what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
        const deadline = give_up.Deadline.default();
        while (!reached(context)) {
            try deadline.check(what);
            _ = self.page.pump();
            clock.sleep(std.time.ns_per_ms);
        }
    }

    /// One request to each server, all of them at once, and their answers.
    fn askEach(self: *Browser, servers: []const *KeepAliveServer) !void {
        var outcomes: [max_servers]Outcome = @splat(.{});
        for (servers, outcomes[0..servers.len]) |server, *outcome| {
            var buffer: [64]u8 = undefined;
            try self.ask(try server.url(&buffer, "/"), .http_1_1, outcome);
        }
        try self.until("the answers", @as([]const Outcome, outcomes[0..servers.len]), Outcome.allArrived);
        for (outcomes[0..servers.len]) |*outcome| try outcome.expectOk();
    }

    /// The network thread has nothing to wake for: one turn and no more after
    /// a call.
    fn expectAsleep(self: *Browser) !void {
        const thread = self.context.networkThread().?;
        const deadline = give_up.Deadline.default();
        var asleep: usize = 0;
        while (asleep < 3) {
            try deadline.check("the network thread to sleep");
            const before = thread.turns.load(.acquire);
            thread.poke();
            while (thread.turns.load(.acquire) == before) {
                try deadline.check("the network thread's turn");
                clock.sleep(std.time.ns_per_ms);
            }
            clock.sleep(20 * std.time.ns_per_ms);
            asleep = if (thread.turns.load(.acquire) == before + 1) asleep + 1 else 0;
        }
    }

    const max_servers = 16;
};

const Servers = struct {
    list: [Browser.max_servers]*KeepAliveServer = undefined,
    count: usize = 0,

    fn start(self: *Servers, count: usize) !void {
        while (self.count < count) : (self.count += 1) self.list[self.count] = try KeepAliveServer.start(testing.allocator, 1);
    }

    fn stop(self: *Servers) void {
        for (self.all()) |server| server.stop();
    }

    fn all(self: *Servers) []*KeepAliveServer {
        return self.list[0..self.count];
    }

    fn sum(self: *Servers, comptime field: []const u8) u32 {
        var n: u32 = 0;
        for (self.all()) |server| n += @field(server, field).load(.acquire);
        return n;
    }

    fn noneOpen(self: *Servers) bool {
        return self.sum("open") == 0;
    }
};

test "six requests at once, and again, and again, take six connections over HTTP/1.1" {
    const server = try KeepAliveServer.start(testing.allocator, 6);
    defer server.stop();
    var browser: Browser = undefined;
    try browser.init(.{});
    defer browser.deinit();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    for (0..3) |_| {
        var outcomes: [6]Outcome = @splat(.{});
        for (&outcomes) |*outcome| try browser.ask(url, .http_1_1, outcome);
        try browser.until("the answers", @as([]const Outcome, &outcomes), Outcome.allArrived);
        for (&outcomes) |*outcome| try outcome.expectOk();
        try testing.expectEqual(@as(u32, 6), server.accepted.load(.acquire));
    }
}

test "a page that has used twelve servers finds its connection to each of them again" {
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(12);
    var browser: Browser = undefined;
    try browser.init(.{});
    defer browser.deinit();
    try browser.askEach(servers.all());
    // One after the other, so that each ends while nothing else runs.
    for (servers.all()) |*server| try browser.askEach(server[0..1]);
    try browser.askEach(servers.all());
    for (servers.all()) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "a page that has used eight servers over HTTP/2 finds its connection to each of them again" {
    if (!setup_file.runs) return error.SkipZigTest;
    var servers: [8]*h2_server.Server = undefined;
    var count: usize = 0;
    defer for (servers[0..count]) |server| server.deinit();
    while (count < servers.len) : (count += 1) servers[count] = try h2_server.Server.start(testing.allocator, .{ .times = 0 });
    var browser: Browser = undefined;
    try browser.init(.{});
    defer browser.deinit();
    try browser.context.configure(.{ .ca_bundle_path = h2_server.root_pem });
    for (0..3) |_| for (servers) |server| {
        var buffer: [160]u8 = undefined;
        var outcome: Outcome = .{};
        try browser.ask(try server.url(&buffer, "/one"), .http_2, &outcome);
        try browser.until("the answer", &outcome, Outcome.arrived);
        try outcome.expectOk();
        try testing.expectEqual(@as(?network.HttpVersion, .http_2), outcome.version);
    };
    for (servers) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "a request that is answered while its thread waits leaves the other connections alone" {
    // Such a request (a synchronous one, some scripts) runs on a multi handle
    // of its own, whose number curl sets to five.
    try leavesTheOthersAlone(null);
}

test "so does one whose wait somebody else may end, as in every page of a browser" {
    var blocking: fetch.internal.BlockingWait = .{};
    try leavesTheOthersAlone(&blocking);
}

fn leavesTheOthersAlone(blocking: ?*fetch.internal.BlockingWait) !void {
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(9);
    var browser: Browser = undefined;
    try browser.init(.{});
    defer browser.deinit();
    try browser.askEach(servers.all());
    for (0..4) |_| {
        var buffer: [64]u8 = undefined;
        const request = try fetch.internal.InternalRequest.init(testing.allocator, try servers.all()[0].url(&buffer, "/"));
        defer request.deinit();
        request.network = &browser.context;
        request.cache_mode = .no_store;
        // The pool of the others.
        request.credentials_mode = .omit;
        var result = try fetch.algorithms.fetch(testing.allocator, request, .{ .blocking = blocking });
        defer result.deinit();
        try testing.expectEqual(@as(u16, 200), result.response.status);
    }
    try testing.expectEqual(@as(usize, 1), browser.context.connectionPoolCount());
    try browser.askEach(servers.all());
    for (servers.all()) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

/// How a request goes out.
const Way = enum {
    /// By the network's thread, as nearly every one.
    thread,
    /// While its own thread waits, by a multi handle that curl makes, and by one that somebody else may wake.
    waiting,
    waiting_for_an_end,

    fn send(way: Way, browser: *Browser, request: *const network.NetworkRequest, route: *const network.Route) !?network.HttpVersion {
        var outcome: Outcome = .{};
        if (way == .thread) {
            _ = try browser.page.start(testing.allocator, request, route, Outcome.record, &outcome);
            try browser.until("the answer", &outcome, Outcome.arrived);
        } else {
            const backend = try network.LibcurlBackend.init(testing.allocator);
            defer backend.deinit();
            var blocking: fetch.internal.BlockingWait = .{};
            if (way == .waiting_for_an_end) backend.blocking = &blocking;
            Outcome.record(&outcome, backend.getBackend().send(testing.allocator, request, route));
        }
        try outcome.expectOk();
        return outcome.version;
    }
};

test "a request is the same by each of the ways that it may go out: its proxy, its headers, its certificates' roots, its version" {
    const proxy = try KeepAliveServer.start(testing.allocator, 1);
    defer proxy.stop();
    const secure: ?*h2_server.Server = if (setup_file.runs) try .start(testing.allocator, .{ .times = 0 }) else null;
    defer if (secure) |server| server.deinit();
    var browser: Browser = undefined;
    try browser.init(.{});
    defer browser.deinit();
    if (secure != null) try browser.context.configure(.{ .ca_bundle_path = h2_server.root_pem });
    var head: [1024]u8 = undefined;
    var head_len: usize = 0;
    for (std.enums.values(Way)) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        // The host is nobody's: only the proxy can answer.
        var buffer: [160]u8 = undefined;
        const request: network.NetworkRequest = .{
            .url = "http://nobody.test:81/path?query",
            .method = "PUT",
            .headers = &.{ .{ .name = "User-Agent", .value = "Crane's" }, .{ .name = "Cookie", .value = "a=b" } },
            .body = null,
            .priority = .{},
        };
        _ = try way.send(&browser, &request, &.{ .network = &browser.context, .proxy = .{ .url = try proxy.url(&buffer, "") } });
        const its = proxy.last[0..proxy.last_len.load(.acquire)];
        if (head_len == 0) {
            head_len = its.len;
            @memcpy(head[0..head_len], its);
            try testing.expect(std.mem.startsWith(u8, its, "PUT http://nobody.test:81/path?query HTTP/1.1\r\n"));
        }
        try testing.expectEqualStrings(head[0..head_len], its);

        const server = secure orelse continue;
        const over_tls: network.NetworkRequest = .{ .url = try server.url(&buffer, "/one"), .method = "GET", .headers = &.{}, .body = null, .http_version = .http_2, .priority = .{} };
        try testing.expectEqual(.http_2, try way.send(&browser, &over_tls, &.{ .network = &browser.context, .cert_options = browser.context.certOptions() }));
    }
    // And on one connection to each.
    try testing.expectEqual(1, proxy.accepted.load(.acquire));
    if (secure) |server| try testing.expectEqual(1, server.accepted.load(.acquire));
}

test "a Browser keeps no more connections than its number, whichever pool they are in, and those that were used last" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(12);
    var browser: Browser = undefined;
    try browser.init(.{ .connections = 5, .look_ns = std.time.ns_per_ms });
    defer browser.deinit();
    // Two pools: a request with credentials is never on the connection of one
    // without.
    for (servers.all(), 0..) |server, i| {
        var buffer: [64]u8 = undefined;
        var outcome: Outcome = .{};
        const request: network.NetworkRequest = .{
            .url = try server.url(&buffer, "/"),
            .method = "GET",
            .headers = &.{},
            .body = null,
            .http_version = .http_1_1,
            .connection_key = .{ .credentials = i % 2 == 0 },
            .priority = .{},
        };
        _ = try browser.page.start(testing.allocator, &request, &.{ .network = &browser.context }, Outcome.record, &outcome);
        try browser.until("the answer", &outcome, Outcome.arrived);
        try outcome.expectOk();
        // curl counts how long one has been idle in whole milliseconds.
        clock.sleep(3 * std.time.ns_per_ms);
    }
    try browser.until("the connections that are too many to end", &servers, struct {
        fn five(all: *Servers) bool {
            return all.sum("open") <= 5;
        }
    }.five);
    // The last five.
    for (servers.all(), 0..) |server, i| try testing.expectEqual(@as(u32, @intFromBool(i >= 7)), server.open.load(.acquire));
}

test "a Browser at rest keeps no connection, and its network thread sleeps" {
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(8);
    var browser: Browser = undefined;
    try browser.init(.{ .idle_ns = 50 * std.time.ns_per_ms, .look_ns = std.time.ns_per_ms });
    defer browser.deinit();
    try browser.askEach(servers.all());
    try browser.until("the end of the connections", &servers, Servers.noneOpen);
    try browser.until("the end of the pools", &browser.context, struct {
        fn gone(context: *network.NetworkContext) bool {
            return context.connectionPoolCount() == 0;
        }
    }.gone);
    try browser.expectAsleep();
    // And it makes new ones when they are wanted.
    try browser.askEach(servers.all());
    try testing.expectEqual(@as(u32, 16), servers.sum("accepted"));
}

/// Who is asked to give memory back: how often, and what the Browser still had
/// then. The first time it is too soon.
const Memory = struct {
    context: *network.NetworkContext,
    asked: std.atomic.Value(u32) = .init(0),
    pools: std.atomic.Value(usize) = .init(0),

    /// The network thread's.
    fn release(context: ?*anyopaque) bool {
        const self: *Memory = @ptrCast(@alignCast(context.?));
        _ = self.pools.fetchAdd(self.context.connectionPoolCount(), .acq_rel);
        return self.asked.fetchAdd(1, .acq_rel) != 0;
    }

    fn askedTwice(self: *Memory) bool {
        return self.asked.load(.acquire) >= 2;
    }

    fn askedThreeTimes(self: *Memory) bool {
        return self.asked.load(.acquire) >= 3;
    }
};

test "a Browser that has come to rest gives back the memory of its connections, once" {
    // It answers six together, so that the Browser is not at rest before all
    // of them have ended.
    const server = try KeepAliveServer.start(testing.allocator, 6);
    defer server.stop();
    var browser: Browser = undefined;
    try browser.init(.{ .idle_ns = 50 * std.time.ns_per_ms, .look_ns = std.time.ns_per_ms });
    defer browser.deinit();
    var memory: Memory = .{ .context = &browser.context };
    browser.context.memory = .{ .context = &memory, .release = Memory.release };
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    // Asked again because it was too soon; then once for each time.
    inline for (.{ Memory.askedTwice, Memory.askedThreeTimes }, 2..) |reached, times| {
        var outcomes: [6]Outcome = @splat(.{});
        for (&outcomes) |*outcome| try browser.ask(url, .http_1_1, outcome);
        try browser.until("the answers", @as([]const Outcome, &outcomes), Outcome.allArrived);
        for (&outcomes) |*outcome| try outcome.expectOk();
        try browser.until("the memory to be given back", &memory, reached);
        try browser.expectAsleep();
        try testing.expectEqual(@as(u32, times), memory.asked.load(.acquire));
    }
    // Each time after the last of them had gone.
    try testing.expectEqual(@as(usize, 0), memory.pools.load(.acquire));
}

test "a connection that nobody uses ends while another request of its pool still waits" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(8);
    var browser: Browser = undefined;
    try browser.init(.{ .idle_ns = 50 * std.time.ns_per_ms, .look_ns = std.time.ns_per_ms });
    defer browser.deinit();
    var waits: Outcome = .{};
    var buffer: [64]u8 = undefined;
    try browser.ask(try servers.all()[0].url(&buffer, KeepAliveServer.held_path), .http_1_1, &waits);
    try browser.askEach(servers.all()[1..]);
    try browser.until("the end of the others", &servers, struct {
        fn one(all: *Servers) bool {
            return all.sum("open") == 1;
        }
    }.one);
    try testing.expectEqual(@as(u32, 1), servers.all()[0].open.load(.acquire));
    try testing.expect(!waits.arrived());
    servers.all()[0].released.store(true, .release);
    try browser.until("the answer that took a while", &waits, Outcome.arrived);
    try waits.expectOk();
}
