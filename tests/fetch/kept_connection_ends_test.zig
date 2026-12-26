//! A kept connection that the server ends (GitHub #1669).
//!
//! A server may end a connection at any time (RFC 9112 9.3.1), so a request
//! may go out on one that is over, or be on its way as it ends. It gets no
//! answer then, and the page is not to hear of it where the request can be
//! made again:
//!
//! - one that has not gone out yet goes out on a new connection, whatever its
//!   method: Chrome, Firefox and Safari do so;
//! - a GET, HEAD or OPTIONS that got nothing is sent again once: all three;
//! - any other request is sent again once only when the server cannot have
//!   applied it (RFC 9110 9.2.2): it never left, no byte of it was
//!   acknowledged as the connection ended, or HTTP/2 says so (GOAWAY's last
//!   stream). Chrome and Firefox send every request of a reused connection
//!   again, so that a server that had read a POST has it twice; Safari sends
//!   none again that has left, and ends it with an error. A purchase made
//!   twice is worse than an error (docs/deviations.md).
//!
//! Where a test does not say otherwise, the server ends TLS and TCP properly,
//! with nothing left unread: a reset would tell the client more than most ends
//! do.

const std = @import("std");
const testing = std.testing;
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;
const network = @import("fetch").network;
const NetworkRequest = network.NetworkRequest;

test "kit/curl's question before a request goes out again is the curl fork's CURLOPT_RESENDFUNCTION" {
    const kit = @import("kit_curl_share");
    if (!kit.trust.enabled) return error.SkipZigTest;
    try testing.expectEqual(@as(c_uint, network.curl_ffi.c.CURLOPT_RESENDFUNCTION), kit.options.CURLOPT_RESENDFUNCTION);
}

const Version = enum { http_2, http_1_1 };

/// The methods, and a body for one that has a body.
const Sent = struct {
    method: []const u8,
    body_len: ?usize = null,
};

const get: Sent = .{ .method = "GET" };
const post: Sent = .{ .method = "POST", .body_len = 1000 };
const large_post: Sent = .{ .method = "POST", .body_len = 2 * 1024 * 1024 };

fn send(setup: *Setup, version: Version, sent: Sent, path: []const u8, body: ?[]const u8, outcome: *Outcome) !void {
    var url_buf: [160]u8 = undefined;
    const request: NetworkRequest = .{
        .url = try setup.server.url(&url_buf, path),
        .method = sent.method,
        .headers = if (body != null) &.{.{ .name = "content-type", .value = "text/plain" }} else &.{},
        .body = body,
        .http_version = switch (version) {
            .http_2 => .http_2,
            .http_1_1 => .http_1_1,
        },
        .network = &setup.context,
        .cert_options = setup.context.certOptions(),
        .priority = .{},
    };
    _ = try setup.page.start(testing.allocator, &request, Outcome.record, outcome);
}

/// A connection that has carried a request, and is kept.
fn openConnection(setup: *Setup, version: Version) !void {
    var first: Outcome = .{};
    try send(setup, version, get, "/first", null, &first);
    try setup.until("the first answer", &first, Outcome.arrived);
    try first.expectOk();
}

fn bodyOf(sent: Sent) !?[]u8 {
    const body = try testing.allocator.alloc(u8, sent.body_len orelse return null);
    for (body, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast((i / 251 + i) % 26));
    return body;
}

/// The server ends the kept connection, and only then a request is made.
fn goesOutAnew(version: Version, goaway: ?server_file.Options.LastStream, sent: Sent) !void {
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0, .goaway = goaway });
    errdefer setup.deinit();
    const body = try bodyOf(sent);
    defer if (body) |bytes| testing.allocator.free(bytes);
    try openConnection(&setup, version);
    setup.server.endConnections();
    try setup.until("the connection's end", &setup, struct {
        fn ended(s: *Setup) bool {
            return s.server.ended.load(.acquire) == 1;
        }
    }.ended);

    const path = server_file.upload_prefix;
    var outcome: Outcome = .{};
    try send(&setup, version, sent, path, body, &outcome);
    try setup.until("the answer", &outcome, Outcome.arrived);
    try outcome.expectOk();
    try testing.expectEqual(@as(u32, 1), setup.server.asked(path));
    try testing.expectEqual(@as(u32, 2), setup.server.accepted.load(.acquire));
    try setup.finish();
}

test "a request goes out on a new connection when the server has ended the kept one" {
    if (!setup_file.runs) return error.SkipZigTest;
    for ([_]Sent{ get, post, large_post }) |sent| {
        errdefer std.debug.print("{s}, {?d} bytes, HTTP/2 without GOAWAY\n", .{ sent.method, sent.body_len });
        try goesOutAnew(.http_2, null, sent);
    }
}

test "a request goes out on a new connection when the server has ended the kept one with GOAWAY" {
    if (!setup_file.runs) return error.SkipZigTest;
    for ([_]Sent{ get, post, large_post }) |sent| {
        errdefer std.debug.print("{s}, {?d} bytes, HTTP/2 with GOAWAY\n", .{ sent.method, sent.body_len });
        try goesOutAnew(.http_2, .looked_at, sent);
    }
}

test "a request goes out on a new connection when the server has ended the kept one over HTTP/1.1" {
    if (!setup_file.runs) return error.SkipZigTest;
    for ([_]Sent{ get, post, large_post }) |sent| {
        errdefer std.debug.print("{s}, {?d} bytes, HTTP/1.1\n", .{ sent.method, sent.body_len });
        try goesOutAnew(.http_1_1, null, sent);
    }
}

/// The server reads the request on the kept connection, and ends the
/// connection for an answer, `times` times. How often it got the request.
fn readAndEnded(version: Version, goaway: ?server_file.Options.LastStream, sent: Sent, times: u32, outcome: *Outcome) !u32 {
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0, .goaway = goaway, .unanswered = times });
    errdefer setup.deinit();
    const body = try bodyOf(sent);
    defer if (body) |bytes| testing.allocator.free(bytes);
    try openConnection(&setup, version);
    const path = server_file.unanswered_prefix;
    try send(&setup, version, sent, path, body, outcome);
    try setup.until("the request's end", outcome, Outcome.arrived);
    const asked = setup.server.asked(path);
    try setup.finish();
    return asked;
}

test "a GET that the server had read as it ended the connection is sent again" {
    if (!setup_file.runs) return error.SkipZigTest;
    inline for (.{ .{ .http_2, null }, .{ .http_2, .looked_at }, .{ .http_1_1, null } }) |way| {
        errdefer std.debug.print("{t}, GOAWAY: {?t}\n", .{ @as(Version, way[0]), @as(?server_file.Options.LastStream, way[1]) });
        var outcome: Outcome = .{};
        const asked = try readAndEnded(way[0], way[1], get, 1, &outcome);
        try outcome.expectOk();
        try testing.expectEqual(@as(u32, 2), asked);
    }
}

test "a GET whose second connection ends as the first did is an error, and is not sent a third time" {
    if (!setup_file.runs) return error.SkipZigTest;
    inline for (.{ .{ .http_2, null }, .{ .http_1_1, null } }) |way| {
        errdefer std.debug.print("{t}\n", .{@as(Version, way[0])});
        var outcome: Outcome = .{};
        const asked = try readAndEnded(way[0], way[1], get, 5, &outcome);
        try testing.expectEqual(@as(usize, 1), outcome.calls);
        try testing.expect(outcome.err != null);
        try testing.expectEqual(@as(u32, 2), asked);
    }
}

test "a POST that the server had read as it ended the connection is an error, and is not sent again" {
    if (!setup_file.runs) return error.SkipZigTest;
    inline for (.{ .{ .http_2, null }, .{ .http_2, .looked_at }, .{ .http_1_1, null } }) |way| {
        errdefer std.debug.print("{t}, GOAWAY: {?t}\n", .{ @as(Version, way[0]), @as(?server_file.Options.LastStream, way[1]) });
        var outcome: Outcome = .{};
        const asked = try readAndEnded(way[0], way[1], post, 1, &outcome);
        try testing.expectEqual(@as(usize, 1), outcome.calls);
        try testing.expect(outcome.err != null);
        try testing.expectEqual(@as(u32, 1), asked);
    }
}

test "a POST that GOAWAY says the server has not looked at is sent again" {
    if (!setup_file.runs) return error.SkipZigTest;
    var outcome: Outcome = .{};
    const asked = try readAndEnded(.http_2, .not_looked_at, post, 1, &outcome);
    try outcome.expectOk();
    try testing.expectEqual(@as(u32, 2), asked);
}

test "a POST that never left as the connection ended is sent again, and one that the server had in part is not" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0 });
    errdefer setup.deinit();
    try openConnection(&setup, .http_2);
    // More than the two systems hold between them, so that the connection
    // takes nothing more while the server does not read.
    const large = try testing.allocator.alloc(u8, 14 * 1024 * 1024);
    defer testing.allocator.free(large);
    @memset(large, 'x');
    var in_part: Outcome = .{};
    try send(&setup, .http_2, post, server_file.stuck_prefix, large, &in_part);
    try setup.until("the server to stop reading", &setup, struct {
        fn stuck(s: *Setup) bool {
            return s.server.stuck.load(.acquire) == 1;
        }
    }.stuck);
    try setup.untilAsleep("while the connection takes nothing");

    const small = "one more thing to buy";
    var never_left: Outcome = .{};
    try send(&setup, .http_2, post, server_file.upload_prefix, small, &never_left);
    try setup.untilAsleep("while the second request waits");
    try testing.expect(!in_part.arrived() and !never_left.arrived());

    setup.server.endConnections();
    try setup.until("the first request's end", &in_part, Outcome.arrived);
    try setup.until("the second request's answer", &never_left, Outcome.arrived);
    try testing.expect(in_part.err != null);
    try testing.expectEqual(@as(u32, 1), setup.server.asked(server_file.stuck_prefix));
    try never_left.expectOk();
    try setup.expectTaken(server_file.upload_prefix, small);
    try testing.expectEqual(@as(u32, 1), setup.server.asked(server_file.upload_prefix));
    try setup.finish();
}

test "requests that wait on one connection when it ends all go out again, over one new connection" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (std.enums.values(server_file.Options.Ending)) |ending| {
        errdefer std.debug.print("the connection's end: {t}\n", .{ending});
        var setup: Setup = undefined;
        try setup.init(.{ .when = .after_the_body, .times = 0, .ending = ending });
        errdefer setup.deinit();
        try openConnection(&setup, .http_2);
        const count = 20;
        var outcomes: [count]Outcome = @splat(.{});
        for (&outcomes) |*outcome| try send(&setup, .http_2, get, server_file.held_prefix, null, outcome);
        const Come = struct {
            fn once(s: *Setup) bool {
                return s.server.asked(server_file.held_prefix) == count;
            }
            fn twice(s: *Setup) bool {
                return s.server.asked(server_file.held_prefix) == 2 * count;
            }
        };
        try setup.until("the requests", &setup, Come.once);
        setup.server.endConnections();
        try setup.until("the requests again", &setup, Come.twice);
        setup.server.release();
        try setup.until("the answers", @as([]const Outcome, &outcomes), Outcome.allArrived);
        for (&outcomes) |*outcome| try outcome.expectOk();
        try testing.expectEqual(@as(u32, 2), setup.server.accepted.load(.acquire));
        try setup.finish();
    }
}
