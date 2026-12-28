//! A connection that is made before anybody asks for something there (HTML's link type "preconnect"), and an address that is looked up ("dns-prefetch"), as a
//! Browser's network keeps them: NetworkScheduler.startEarly. What a page's links do with them is tests/html/sites2_preconnect_test.zig's.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const platform = @import("platform");
const network = @import("fetch").network;
const NetworkScheduler = network.NetworkScheduler;
const NetworkRequest = network.NetworkRequest;
const NetworkResponse = network.NetworkResponse;
const NetworkError = network.NetworkError;
const kit = @import("kit_curl_share");
const http2 = @import("platform_options").http2;
const h2 = @import("net2_h2_server.zig");
const KeepAliveServer = @import("keep_alive_server.zig").KeepAliveServer;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const Agent = struct {
    context: network.NetworkContext,
    scheduler: NetworkScheduler,
    proxy: ?network.ProxyConfig,

    fn start(self: *Agent) !void {
        try network.globalInit();
        errdefer network.globalCleanup();
        self.context = network.NetworkContext.init(testing.allocator);
        errdefer self.context.deinit();
        try self.context.configure(.{ .ca_bundle_path = h2.root_pem });
        self.scheduler = NetworkScheduler.init(testing.allocator);
        self.proxy = null;
    }

    fn stop(self: *Agent) void {
        self.scheduler.deinit();
        self.context.deinit();
        network.globalCleanup();
    }

    fn requestFor(_: *Agent, url: []const u8, early: NetworkRequest.Early) NetworkRequest {
        return .{ .url = url, .method = "GET", .headers = &.{}, .body = null, .http_version = .http_2, .early = early };
    }

    fn route(self: *Agent) network.Route {
        return .{ .proxy = self.proxy, .cert_options = self.context.certOptions(), .network = &self.context };
    }

    fn startEarly(self: *Agent, url: []const u8, early: NetworkRequest.Early) !void {
        const request = self.requestFor(url, early);
        try self.scheduler.startEarly(&request, &self.route());
    }

    /// `count` GETs of `url` at a time, each answered with 200.
    fn get(self: *Agent, url: []const u8, comptime count: usize) !void {
        const request = self.requestFor(url, .no);
        try self.send(&request, count);
    }

    fn send(self: *Agent, request: *const NetworkRequest, count: usize) !void {
        var answered: Answered = .{};
        for (0..count) |_| _ = try self.scheduler.start(testing.allocator, request, &self.route(), Answered.one, &answered);
        const waiting: give_up.Deadline = .default();
        while (answered.all < count) {
            if (!waiting.on("the answers")) return error.NoAnswer;
            _ = self.scheduler.pump();
            clock.sleep(std.time.ns_per_ms);
        }
        try testing.expectEqual(count, answered.ok);
    }

    const Answered = struct {
        all: usize = 0,
        ok: usize = 0,

        fn one(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
            const self: *Answered = @ptrCast(@alignCast(context.?));
            self.all += 1;
            var response = result catch |err| return std.debug.print("a request failed: {t}\n", .{err});
            defer response.deinit();
            if (response.status == 200) self.ok += 1;
        }
    };
};

fn untilIs(what: []const u8, value: *const std.atomic.Value(u32), wanted: u32) !void {
    const waiting: give_up.Deadline = .default();
    while (value.load(.acquire) != wanted) {
        if (!waiting.on(what)) return error.TestUnexpectedResult;
        clock.sleep(std.time.ns_per_ms);
    }
}

fn untilShaken(server: *const h2.Server, wanted: u32) !void {
    const waiting: give_up.Deadline = .default();
    while (server.counts().handshakes != wanted) {
        if (!waiting.on("the handshake")) return error.TestUnexpectedResult;
        clock.sleep(std.time.ns_per_ms);
    }
}

test "the kit's numbers for a connection and a lookup ahead are curl.h's" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const c = network.curl_ffi.c;
    try testing.expectEqual(@as(c_uint, @intCast(c.CURLOPT_CONNECT_ONLY)), kit.options.CURLOPT_CONNECT_ONLY);
    try testing.expectEqual(@as(c_long, c.CURL_CONNECT_ONLY_POOL), kit.options.CURL_CONNECT_ONLY_POOL);
    try testing.expectEqual(@as(c_uint, @intCast(c.CURLOPT_OPENSOCKETFUNCTION)), kit.options.CURLOPT_OPENSOCKETFUNCTION);
    try testing.expectEqual(@as(c_uint, @intCast(c.CURLOPT_OPENSOCKETDATA)), kit.options.CURLOPT_OPENSOCKETDATA);
    try testing.expectEqual(@as(c_int, c.CURL_SOCKET_BAD), kit.options.CURL_SOCKET_BAD);
    try testing.expectEqual(@as(c_uint, @intCast(c.CURLE_COULDNT_CONNECT)), kit.options.CURLE_COULDNT_CONNECT);
    try testing.expectEqual(@as(c_uint, @intCast(c.CURLE_ABORTED_BY_CALLBACK)), kit.options.CURLE_ABORTED_BY_CALLBACK);
}

test "a connection made ahead carries the first request, and nothing is sent on it before" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const server = try KeepAliveServer.start(testing.allocator, 1);
    defer server.stop();
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    try agent.startEarly(url, .connection);
    try untilIs("the connection", &server.accepted, 1);
    try testing.expectEqual(@as(u32, 0), server.asked.load(.acquire));
    try testing.expectEqual(@as(usize, 0), agent.scheduler.inFlight());
    try agent.get(url, 1);
    // One more is not needed: there is one that nobody uses.
    try agent.startEarly(url, .connection);
    try agent.get(url, 1);
    try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
    try testing.expectEqual(@as(u32, 2), server.asked.load(.acquire));
}

test "over TLS the handshake is done ahead, whichever version of HTTP it chooses, and a burst of HTTP/2 goes out on the one connection" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    for ([_]h2.Protocols{ .h2, .http1_only }) |protocols| {
        errdefer std.debug.print("{t}\n", .{protocols});
        const server = try h2.Server.start(testing.allocator, .{ .protocols = protocols });
        defer server.deinit();
        var agent: Agent = undefined;
        try agent.start();
        defer agent.stop();
        var buffer: [64]u8 = undefined;
        const url = try server.url(&buffer, "/");
        try agent.startEarly(url, .connection);
        try untilShaken(server, 1);
        try testing.expectEqual(@as(u32, 0), server.counts().requests);
        if (protocols == .h2) try agent.get(url, 12) else try agent.get(url, 1);
        const counts = server.counts();
        try testing.expectEqual(@as(u32, 1), counts.accepted);
        try testing.expectEqual(@as(u32, 1), counts.used);
    }
}

test "a request that comes while the connection is being made waits for it and makes none" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    for ([_]h2.Protocols{ .h2, .http1_only }) |protocols| {
        errdefer std.debug.print("{t}\n", .{protocols});
        const server = try h2.Server.start(testing.allocator, .{ .protocols = protocols, .first_handshake_delay_ms = 100 });
        defer server.deinit();
        var agent: Agent = undefined;
        try agent.start();
        defer agent.stop();
        // For as long as it takes, on any machine.
        agent.context.keeping.early_wait_ns = std.time.ns_per_hour;
        var buffer: [64]u8 = undefined;
        const url = try server.url(&buffer, "/");
        try agent.startEarly(url, .connection);
        // One for a site that is being connected to is one too many.
        try agent.startEarly(url, .connection);
        try agent.get(url, 1);
        try testing.expectEqual(@as(u32, 1), server.counts().accepted);
    }
}

test "a connection ahead that cannot be made holds nobody up" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    agent.context.keeping.early_wait_ns = std.time.ns_per_hour;
    // Nobody listens there.
    try agent.startEarly("http://127.0.0.1:1/", .connection);
    const refused = agent.requestFor("http://127.0.0.1:1/", .no);
    var answered: Agent.Answered = .{};
    _ = try agent.scheduler.start(testing.allocator, &refused, &agent.route(), struct {
        fn over(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
            const it: *Agent.Answered = @ptrCast(@alignCast(context.?));
            it.all += 1;
            var response = result catch return;
            response.deinit();
            it.ok += 1;
        }
    }.over, &answered);
    const waiting: give_up.Deadline = .default();
    while (answered.all == 0 and waiting.on("the refusal")) {
        _ = agent.scheduler.pump();
        clock.sleep(std.time.ns_per_ms);
    }
    try testing.expectEqual(Agent.Answered{ .all = 1, .ok = 0 }, answered);
}

test "a connection ahead is for the requests with its key alone: its page's site, its credentials and its proxy" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const a: network.network_context.ConnectionKey = .{ .partition = "http://a.test", .credentials = true };
    for ([_]network.network_context.ConnectionKey{ a, .{ .partition = "http://b.test", .credentials = true }, .{ .partition = "http://a.test", .credentials = false }, .{ .partition = null, .credentials = true } }, 0..) |key, i| {
        errdefer std.debug.print("key {d}\n", .{i});
        const server = try KeepAliveServer.start(testing.allocator, 1);
        defer server.stop();
        var agent: Agent = undefined;
        try agent.start();
        defer agent.stop();
        // A request with the same key waits for it, on any machine.
        agent.context.keeping.early_wait_ns = std.time.ns_per_hour;
        var buffer: [64]u8 = undefined;
        const url = try server.url(&buffer, "/");
        var early = agent.requestFor(url, .connection);
        early.connection_key = a;
        try agent.scheduler.startEarly(&early, &agent.route());
        if (i != 0) try untilIs("the connection", &server.accepted, 1);
        var request = agent.requestFor(url, .no);
        request.connection_key = key;
        try agent.send(&request, 1);
        try testing.expectEqual(@as(u32, if (i == 0) 1 else 2), server.accepted.load(.acquire));
    }

    // One to the site itself, and one to the proxy that the site is reached through.
    const site = try KeepAliveServer.start(testing.allocator, 1);
    defer site.stop();
    const proxy = try KeepAliveServer.start(testing.allocator, 1);
    defer proxy.stop();
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    var buffers: [2][64]u8 = undefined;
    const url = try site.url(&buffers[0], "/");
    try agent.startEarly(url, .connection);
    try untilIs("the connection", &site.accepted, 1);
    const through = agent.requestFor(url, .no);
    agent.proxy = .{ .url = try proxy.url(&buffers[1], "") };
    try agent.send(&through, 1);
    try testing.expectEqual(@as(u32, 0), site.asked.load(.acquire));
    try testing.expectEqual(@as(u32, 1), proxy.asked.load(.acquire));
    try testing.expectEqual(@as(u32, 1), proxy.accepted.load(.acquire));
    // The proxy's is there for the next early one, which makes none.
    var early = through;
    early.early = .connection;
    try agent.scheduler.startEarly(&early, &agent.route());
    try agent.send(&through, 1);
    try testing.expectEqual(@as(u32, 1), proxy.accepted.load(.acquire));
    // And the site's is there for who goes there directly.
    agent.proxy = null;
    try agent.get(url, 1);
    try testing.expectEqual(@as(u32, 1), site.accepted.load(.acquire));
}

test "no connection is made ahead to an address that its page may not reach" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const server = try KeepAliveServer.start(testing.allocator, 1);
    defer server.stop();
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    var early = agent.requestFor(url, .connection);
    early.reach = .public_alone;
    try agent.scheduler.startEarly(&early, &agent.route());
    // The same pool, and the same thread, after it.
    try agent.get(url, 1);
    try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "a page has twenty connections made ahead at a time" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const next = try KeepAliveServer.start(testing.allocator, 1);
    defer next.stop();
    // Takes a connection, and never answers its handshake.
    const Silent = struct {
        listener: LoopbackListener,
        streams: [64]std.Io.net.Stream = undefined,
        accepted: std.atomic.Value(u32) = .init(0),

        fn run(self: *@This()) void {
            while (self.listener.accept()) |stream| {
                const n = self.accepted.load(.acquire);
                self.streams[n] = stream;
                self.accepted.store(n + 1, .release);
            }
        }
    };
    var server: Silent = .{ .listener = try LoopbackListener.open(.{}) };
    const thread = try std.Thread.spawn(.{}, Silent.run, .{&server});
    var over = false;
    defer if (!over) {
        server.listener.stop();
        thread.join();
        server.listener.close();
    };
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "https://127.0.0.1:{d}/", .{server.listener.port()});
    // Each has a site of its own, so that none is one too many for its own.
    for (0..50) |i| {
        var name: [32]u8 = undefined;
        var early = agent.requestFor(url, .connection);
        early.connection_key = .{ .partition = try std.fmt.bufPrint(&name, "http://a{d}.test", .{i}), .credentials = true };
        try agent.scheduler.startEarly(&early, &agent.route());
    }
    try untilIs("the connections", &server.accepted, 20);
    // Another page of the Browser has as many of its own.
    var other = NetworkScheduler.init(testing.allocator);
    defer other.deinit();
    var early = agent.requestFor(url, .connection);
    early.connection_key = .{ .partition = "http://other.test", .credentials = true };
    try other.startEarly(&early, &agent.route());
    try untilIs("the other page's", &server.accepted, 21);
    server.listener.stop();
    thread.join();
    for (server.streams[0..server.accepted.load(.acquire)]) |stream| stream.close(testing.io);
    server.listener.close();
    over = true;
    try testing.expectEqual(@as(u32, 21), server.accepted.load(.acquire));
    // Once those are over there is room again.
    const next_url = try next.url(&buffer, "/");
    const waiting: give_up.Deadline = .default();
    while (next.accepted.load(.acquire) == 0) {
        if (!waiting.on("room")) return error.TestUnexpectedResult;
        try agent.startEarly(next_url, .connection);
        clock.sleep(std.time.ns_per_ms);
    }
}

test "an address is looked up ahead, and no connection made" {
    if (!kit.trust.enabled or comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const server = try KeepAliveServer.start(testing.allocator, 1);
    defer server.stop();
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    // (The testing platform counts the names under .test, and knows no host of one.)
    const before = platform.adapter.testNameLookups().asked;
    try agent.startEarly("http://early.sites2.test/", .lookup);
    const waiting: give_up.Deadline = .default();
    while (platform.adapter.testNameLookups().asked == before) {
        if (!waiting.on("the lookup")) return error.TestUnexpectedResult;
        clock.sleep(std.time.ns_per_ms);
    }
    // An address needs none, and a server there hears nothing of it.
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    try agent.startEarly(url, .lookup);
    try agent.get(url, 1);
    try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
    try testing.expectEqual(before + 1, platform.adapter.testNameLookups().asked);
}

test "a lookup sends nothing on a connection that is there already, and leaves it to who asks next" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    const server = try KeepAliveServer.start(testing.allocator, 1);
    defer server.stop();
    var agent: Agent = undefined;
    try agent.start();
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    try agent.get(url, 1);
    // Its connection is kept, and nobody uses it.
    try agent.startEarly(url, .lookup);
    try untilIs("the lookup", &agent.scheduler.port.?.early[1], 0);
    try testing.expectEqual(@as(u32, 1), server.asked.load(.acquire));
    try agent.get(url, 1);
    try testing.expectEqual(@as(u32, 2), server.asked.load(.acquire));
    try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "over TLS a connection that is there already is left as it is by a lookup and by one more made ahead, whichever version of HTTP it speaks" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    for ([_]h2.Protocols{ .h2, .http1_only }) |protocols| {
        errdefer std.debug.print("{t}\n", .{protocols});
        const server = try h2.Server.start(testing.allocator, .{ .protocols = protocols });
        defer server.deinit();
        var agent: Agent = undefined;
        try agent.start();
        defer agent.stop();
        var buffer: [64]u8 = undefined;
        const url = try server.url(&buffer, "/");
        try agent.get(url, 1);
        for ([_]NetworkRequest.Early{ .connection, .lookup }, 0..) |early, i| {
            try agent.startEarly(url, early);
            try untilIs("the one ahead", &agent.scheduler.port.?.early[i], 0);
        }
        try testing.expectEqual(@as(u32, 1), server.counts().requests);
        try agent.get(url, 1);
        const counts = server.counts();
        try testing.expectEqual(@as(u32, 2), counts.requests);
        try testing.expectEqual(@as(u32, 1), counts.accepted);
        try testing.expectEqual(@as(u32, 1), counts.handshakes);
    }
}
