//! A Browser's connections to an HTTP/2 server it meets for the first time,
//! and to one it already knows (queue 221, lane net2).
//!
//! Neither Chrome nor Firefox throttles a server whose HTTP/2 support is
//! unknown: both start their connections at once (Chrome
//! net/http/http_stream_factory_job.cc Job::ShouldThrottleConnectForSpdy
//! asks HttpServerProperties::GetSupportsSpdy; Firefox
//! netwerk/protocol/http/ConnectionEntry.cpp RestrictConnections needs
//! mUsingSpdy). When the first one's handshake chooses h2, Chrome hands the
//! session to every request still waiting and closes their half-made
//! connections (SpdySessionPool::UpdatePendingRequests ->
//! Job::OnSpdySessionAvailable: "No need for the connection any more ...
//! connection_->ResetAndCloseSocket()"). Measured with Chrome 157 against a
//! local server (50 images from an HTTP/2 origin, each answered after 1 s):
//! six TCP connections, one TLS handshake, every request on one connection.
//! Crane finished all six handshakes and spread the requests over six.
//!
//! A server Chrome knows speaks HTTP/2 gets one connection; the other
//! requests wait for its session - but at most kHTTP2ThrottleMs (300 ms,
//! http_stream_factory_job.h): then they connect too (ResumeInitConnection),
//! so one slow handshake does not hold every request.
//!
//! The server is tests/fetch/net2_h2_server.zig (an HTTPS server speaking
//! HTTP/2 over the kit's mbedTLS and nghttp2), which counts the connections
//! that carried requests; the client is a Browser's NetworkContext and an
//! agent's NetworkScheduler.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const network = fetch.network;
const NetworkScheduler = network.NetworkScheduler;
const NetworkRequest = network.NetworkRequest;
const NetworkResponse = network.NetworkResponse;
const NetworkError = network.NetworkError;
const kit = @import("kit_curl_share");
const http2 = @import("platform_options").http2;
const h2 = @import("net2_h2_server.zig");

const Outcome = struct {
    calls: usize = 0,
    status: u16 = 0,
    err: ?NetworkError = null,

    fn record(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
        const self: *Outcome = @ptrCast(@alignCast(context.?));
        self.calls += 1;
        var response = result catch |err| {
            self.err = err;
            return;
        };
        defer response.deinit();
        self.status = response.status;
    }
};

/// A GET as fetch makes one: HTTP/2 where the handshake's ALPN chooses it
/// (CURL_HTTP_VERSION_2TLS; NetworkRequest's own default is HTTP/1.1).
fn get(url: []const u8) NetworkRequest {
    return .{ .url = url, .method = "GET", .headers = &.{}, .body = null, .http_version = .http_2 };
}

const Wait = struct {
    server: *h2.Server,
    requests: u32 = 0,
    outcomes: []Outcome = &.{},

    fn requestsArrived(ctx: *anyopaque) bool {
        const self: *Wait = @ptrCast(@alignCast(ctx));
        return self.server.counts().requests >= self.requests;
    }

    fn allDone(ctx: *anyopaque) bool {
        const self: *Wait = @ptrCast(@alignCast(ctx));
        for (self.outcomes) |o| if (o.calls == 0) return false;
        return true;
    }
};

fn pumpUntil(scheduler: *NetworkScheduler, done: *const fn (*anyopaque) bool, ctx: *anyopaque) bool {
    const waiting: give_up.Deadline = .default();
    while (!done(ctx)) {
        if (!waiting.on("the requests")) return false;
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms);
    }
    return true;
}

fn expectAllOk(outcomes: []const Outcome) !void {
    for (outcomes) |o| {
        if (o.err) |err| std.debug.print("transfer failed: {s}\n", .{@errorName(err)});
        try testing.expectEqual(@as(usize, 1), o.calls);
        try testing.expectEqual(@as(u16, 200), o.status);
    }
}

/// A Browser that trusts the test server's root (its requests carry
/// `certOptions()`, as fetch's buildNetworkRequest gives them).
fn browserContext() !network.NetworkContext {
    var context = network.NetworkContext.init(testing.allocator);
    errdefer context.deinit();
    try context.configure(.{ .ca_bundle_path = h2.root_pem });
    return context;
}

test "a burst to an HTTP/2 server met for the first time rides one connection, as in Chrome" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    const server = try h2.Server.start(testing.allocator, .{});
    defer server.deinit();
    var context = try browserContext();
    defer context.deinit();
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();

    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/image"));
    server.hold();
    var outcomes: [50]Outcome = @splat(.{});
    for (&outcomes) |*outcome| _ = try scheduler.start(testing.allocator, &request, &.{ .network = &context, .cert_options = context.certOptions() }, Outcome.record, outcome);
    var wait: Wait = .{ .server = server, .requests = outcomes.len, .outcomes = &outcomes };
    const arrived = pumpUntil(&scheduler, Wait.requestsArrived, &wait);
    const counts = server.counts();
    std.debug.print("first contact: {d} TCP, {d} TLS, {d} requests on {d} connection(s); last handshake error -0x{x}\n", .{ counts.accepted, counts.handshakes, counts.requests, counts.used, -counts.last_error });
    try testing.expect(arrived);
    // Chrome 157: every request on the one connection whose handshake chose
    // h2 first; the others' connections closed.
    try testing.expectEqual(@as(u32, 1), counts.used);
    server.release();
    try testing.expect(pumpUntil(&scheduler, Wait.allDone, &wait));
    try expectAllOk(&outcomes);
}

test "once a server is known to speak HTTP/2, a burst after its connections closed opens one" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    const server = try h2.Server.start(testing.allocator, .{ .first_handshake_delay_ms = 400, .delayed_connection = 1 });
    defer server.deinit();
    var context = try browserContext();
    defer context.deinit();
    // The burst waits for the one connection for as long as that takes, on any machine: here its handshake takes longer than a request would wait
    // (`Keeping.session_wait_ns`), as it does where there is much else to do (GitHub #2223).
    context.keeping.session_wait_ns = std.time.ns_per_hour;
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();

    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/image"));
    // Learn it: one request.
    var first: [1]Outcome = @splat(.{});
    _ = try scheduler.start(testing.allocator, &request, &.{ .network = &context, .cert_options = context.certOptions() }, Outcome.record, &first[0]);
    var learn: Wait = .{ .server = server, .outcomes = &first };
    try testing.expect(pumpUntil(&scheduler, Wait.allDone, &learn));
    try expectAllOk(&first);
    // The server goes away; the Browser remembers.
    server.dropConnections();
    const before = server.counts();
    server.hold();
    var outcomes: [50]Outcome = @splat(.{});
    for (&outcomes) |*outcome| _ = try scheduler.start(testing.allocator, &request, &.{ .network = &context, .cert_options = context.certOptions() }, Outcome.record, outcome);
    var wait: Wait = .{ .server = server, .requests = before.requests + @as(u32, @intCast(outcomes.len)), .outcomes = &outcomes };
    const arrived = pumpUntil(&scheduler, Wait.requestsArrived, &wait);
    const after = server.counts();
    std.debug.print("known: {d} TCP, {d} TLS, {d} requests on {d} connection(s)\n", .{ after.accepted - before.accepted, after.handshakes - before.handshakes, after.requests - before.requests, after.used - before.used });
    try testing.expect(arrived);
    try testing.expectEqual(@as(u32, 1), after.accepted - before.accepted);
    try testing.expectEqual(@as(u32, 1), after.used - before.used);
    server.release();
    try testing.expect(pumpUntil(&scheduler, Wait.allDone, &wait));
    try expectAllOk(&outcomes);
}

test "an HTTP/1.1 server met for the first time still gets six connections at once: no throttle on an unknown server" {
    if (!kit.trust.enabled) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    const server = try h2.Server.start(testing.allocator, .{ .protocols = .http1_only });
    defer server.deinit();
    var context = try browserContext();
    defer context.deinit();
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();

    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/image"));
    server.hold();
    var outcomes: [8]Outcome = @splat(.{});
    for (&outcomes) |*outcome| _ = try scheduler.start(testing.allocator, &request, &.{ .network = &context, .cert_options = context.certOptions() }, Outcome.record, outcome);
    var wait: Wait = .{ .server = server, .requests = 6, .outcomes = &outcomes };
    const arrived = pumpUntil(&scheduler, Wait.requestsArrived, &wait);
    const counts = server.counts();
    std.debug.print("HTTP/1.1 first contact: {d} TCP, {d} TLS, {d} requests on {d} connection(s)\n", .{ counts.accepted, counts.handshakes, counts.requests, counts.used });
    try testing.expect(arrived);
    try testing.expectEqual(@as(u32, 6), counts.used);
    server.release();
    try testing.expect(pumpUntil(&scheduler, Wait.allDone, &wait));
    try expectAllOk(&outcomes);
}

test "a first handshake that does not end, to a server known to speak HTTP/2, holds no request for longer than Keeping.session_wait_ns, as in Chrome" {
    if (!http2 or !kit.trust.enabled) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    const server = try h2.Server.start(testing.allocator, .{ .holds_handshake = true });
    defer server.deinit();
    var context = try browserContext();
    defer context.deinit();
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();

    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/image"));
    // Known from before (a handshake or a response of an earlier visit).
    var destination_buf: [network.network_context.max_group_key]u8 = undefined;
    const destination = network.network_context.connectionGroupOf(&destination_buf, request.url, request.connection_key).?;
    try context.noteMultiplexed(destination);
    try testing.expect(context.multiplexes(destination));
    var outcomes: [10]Outcome = @splat(.{});
    for (&outcomes) |*outcome| _ = try scheduler.start(testing.allocator, &request, &.{ .network = &context, .cert_options = context.certOptions() }, Outcome.record, outcome);
    var wait: Wait = .{ .server = server, .outcomes = &outcomes };
    // Chrome resumes its throttled jobs after kHTTP2ThrottleMs. Every request - the one whose connection is held up too - rides the connection
    // that answers first: none waits for the first one's handshake (Chromium hands the session to its blocking request as well).
    try testing.expect(pumpUntil(&scheduler, Wait.allDone, &wait));
    try expectAllOk(&outcomes);
    const counts = server.counts();
    std.debug.print("held first handshake: {d} TCP, {d} TLS, {d} requests on {d} connection(s)\n", .{ counts.accepted, counts.handshakes, counts.requests, counts.used });
    try testing.expect(server.holds_handshake.load(.acquire));
    try testing.expectEqual(1, counts.used);
    // And the others connect within the six that a destination has.
    try testing.expect(counts.accepted > 1 and counts.accepted <= 6);
    server.letHandshake();
}
