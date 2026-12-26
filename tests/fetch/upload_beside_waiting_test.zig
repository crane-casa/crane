//! An upload beside a request that waits for its answer, on one HTTP/2
//! connection (GitHub #1633): the upload goes on, as in Chrome, Firefox and
//! Safari.
//!
//! curl runs the transfers of a connection one after the other, and polls
//! its socket for what they want. Its TLS filter keeps one note for the
//! whole connection, "needs to read" (lib/vtls/vtls.c
//! Curl_ssl_adjust_pollset, `io_need`), and while that stands the socket is
//! polled for reading only. A read that found nothing used to set it: when
//! the transfer that ran last only waited for its answer, an upload that ran
//! before it was not polled for sending any more, and stood still until the
//! server said something. The note is for a write that must read first.
//!
//! So the tests ask for both sides of it: an upload goes on whatever waits
//! beside it; and the network thread sleeps where an upload has to wait
//! itself - for its window, or for the handshake. They count the thread's
//! turns, one for each wait, and no time.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const platform = @import("platform");
const kit = @import("kit_curl_share");
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;
const net2 = @import("net2_h2_server.zig");
const NetworkRequest = @import("fetch").network.NetworkRequest;
const tls = kit.trust.boringssl;
const libc = std.c;

/// Many times what curl takes in at once: 64 KiB.
const upload_len = 2 * 1024 * 1024;

fn makeBody(len: usize, number: usize) ![]u8 {
    const body = try testing.allocator.alloc(u8, len);
    for (body, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast((number + i / 251 + i) % 26));
    return body;
}

/// The page's connection is open and speaks HTTP/2.
fn openConnection(setup: *Setup) !void {
    var first: Outcome = .{};
    _ = try setup.get(&setup.page, "/first", &first);
    try setup.until("the first answer", &first, Outcome.arrived);
    try first.expectOk();
}

/// The turns the network thread takes in at least 300 ms from now: a sleep
/// never ends early, and a thread that does not sleep turns in any slice of
/// it that it is given.
fn turnsMeanwhile(setup: *Setup) u64 {
    const thread = setup.context.networkThread().?;
    const before = thread.turns.load(.acquire);
    clock.sleep(300 * std.time.ns_per_ms);
    return thread.turns.load(.acquire) - before;
}

/// Uploads of these lengths, begun in this order, and after them a request
/// whose answer takes a while, if `request_after`.
fn uploadsBesideOthers(comptime lens: []const usize, request_after: bool) !void {
    const count = lens.len;
    var setup: Setup = undefined;
    // The server takes each upload at once, with room for all of it.
    try setup.init(.{ .when = .after_the_body, .times = 0 });
    errdefer setup.deinit();
    // It answers none before all have come: an answer wakes the thread, and
    // so the uploads that are left.
    setup.server.answers_uploads.store(false, .release);
    try openConnection(&setup);
    var bodies: [count][]u8 = undefined;
    var made: usize = 0;
    defer for (bodies[0..made]) |body| testing.allocator.free(body);
    var paths: [count][32]u8 = undefined;
    var names: [count][]const u8 = undefined;
    var outcomes: [count]Outcome = @splat(.{});
    for (&bodies, &paths, &names, &outcomes, 0..) |*body, *path, *name, *outcome, i| {
        body.* = try makeBody(lens[i], i);
        made += 1;
        name.* = try std.fmt.bufPrint(path, "{s}/{d}", .{ server_file.upload_prefix, i });
        _ = try setup.upload(&setup.page, name.*, body.*, outcome);
    }
    var waits: Outcome = .{};
    if (request_after) _ = try setup.get(&setup.page, server_file.held_prefix, &waits);
    try setup.until("the uploads to come whole", &setup, struct {
        fn whole(s: *Setup) bool {
            return s.server.taken.load(.acquire) == count;
        }
    }.whole);
    setup.server.answers_uploads.store(true, .release);
    const uploaded: []const Outcome = &outcomes;
    try setup.until("the uploads' answers", uploaded, Outcome.allArrived);
    try testing.expect(!waits.arrived());
    for (names, bodies, outcomes) |name, body, outcome| {
        try outcome.expectOk();
        try setup.expectTaken(name, body);
    }
    // One connection carried them all.
    try testing.expectEqual(@as(u32, 1), setup.server.accepted.load(.acquire));
    if (request_after) {
        setup.server.release();
        try setup.until("the answer that took a while", &waits, Outcome.arrived);
        try waits.expectOk();
    }
    try setup.finish();
}

test "an upload goes on while a request that was made after it waits for its answer" {
    if (!setup_file.runs) return error.SkipZigTest;
    try uploadsBesideOthers(&.{upload_len}, true);
}

test "the longest of twenty uploads goes on when the others only wait for their answers" {
    if (!setup_file.runs) return error.SkipZigTest;
    try uploadsBesideOthers(&([_]usize{upload_len} ++ @as([19]usize, @splat(64 * 1024))), false);
}

test "an upload that may send nothing leaves the network thread asleep, and goes on when it may" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    // The server gives the first upload no room until a second one has come.
    try setup.init(.{ .when = .before_the_body, .gather = 2 });
    errdefer setup.deinit();
    try openConnection(&setup);
    const body = try makeBody(upload_len, 0);
    defer testing.allocator.free(body);
    var one: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.upload_prefix ++ "/1", body, &one);
    var waits: Outcome = .{};
    _ = try setup.get(&setup.page, server_file.held_prefix, &waits);
    try setup.until("both requests", &setup, struct {
        fn come(s: *Setup) bool {
            return s.server.asked(server_file.upload_prefix ++ "/1") == 1 and s.server.asked(server_file.held_prefix) == 1;
        }
    }.come);
    // What was still on its way to the thread has come after a first look.
    _ = turnsMeanwhile(&setup);
    const turns = turnsMeanwhile(&setup);
    if (turns > 2) std.debug.print("the network thread turned {d} times while the upload had no window\n", .{turns});
    try testing.expect(turns <= 2);

    var two: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.upload_prefix ++ "/2", body, &two);
    try setup.until("the first upload's answer", &one, Outcome.arrived);
    try setup.until("the second upload's answer", &two, Outcome.arrived);
    try one.expectOk();
    try two.expectOk();
    try setup.expectTaken(server_file.upload_prefix ++ "/1", body);
    try setup.expectTaken(server_file.upload_prefix ++ "/2", body);
    setup.server.release();
    try setup.until("the answer that took a while", &waits, Outcome.arrived);
    try setup.finish();
}

test "an upload whose handshake waits for the server leaves the network thread asleep, and arrives after it" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0, .holds_handshake = true });
    errdefer setup.deinit();
    const body = try makeBody(upload_len, 0);
    defer testing.allocator.free(body);
    var uploaded: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.upload_prefix, body, &uploaded);
    try setup.until("the connection", &setup, struct {
        fn made(s: *Setup) bool {
            return s.server.accepted.load(.acquire) != 0;
        }
    }.made);
    _ = turnsMeanwhile(&setup);
    const turns = turnsMeanwhile(&setup);
    // curl's own look at a connection that is being made: once a second at most.
    if (turns > 4) std.debug.print("the network thread turned {d} times while the handshake waited\n", .{turns});
    try testing.expect(turns <= 4);
    setup.server.release();
    try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    try uploaded.expectOk();
    try setup.expectTaken(server_file.upload_prefix, body);
    try setup.finish();
}

test "an upload over HTTP/1.1 goes on while a request that was made after it waits for its answer" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{ .times = 0 });
    errdefer setup.deinit();
    const body = try makeBody(upload_len, 0);
    defer testing.allocator.free(body);
    var url_buf: [160]u8 = undefined;
    var request: NetworkRequest = .{
        .url = try setup.server.url(&url_buf, server_file.upload_prefix),
        .method = "POST",
        .headers = &.{.{ .name = "content-type", .value = "text/plain" }},
        .body = body,
        .http_version = .http_1_1,
        .network = &setup.context,
        .cert_options = setup.context.certOptions(),
        .priority = .{},
    };
    // The server keeps the upload's answer back, so that both wait at once.
    setup.server.answers_uploads.store(false, .release);
    var uploaded: Outcome = .{};
    _ = try setup.page.start(testing.allocator, &request, Outcome.record, &uploaded);
    var other: Outcome = .{};
    var other_url: [160]u8 = undefined;
    request.url = try setup.server.url(&other_url, server_file.upload_prefix ++ "/other");
    _ = try setup.page.start(testing.allocator, &request, Outcome.record, &other);
    try setup.until("both uploads", &setup, struct {
        fn whole(s: *Setup) bool {
            return s.server.taken.load(.acquire) == 2;
        }
    }.whole);
    setup.server.answers_uploads.store(true, .release);
    try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    try setup.until("the other's answer", &other, Outcome.arrived);
    try uploaded.expectOk();
    try other.expectOk();
    try testing.expectEqual(@as(?@TypeOf(uploaded.version.?), .http_1_1), uploaded.version);
    try setup.finish();
}

/// A TLS 1.3 server for one HTTP/1.1 upload, over BoringSSL: in the middle
/// of the body it changes its keys and asks the client to do so too
/// (RFC 8446 4.6.3), with an interim answer that carries the message.
const KeyUpdateServer = struct {
    listener: libc.fd_t,
    port: u16,
    ctx: *tls.SSL_CTX,
    stop: std.atomic.Value(bool) = .init(false),
    /// KeyUpdate messages of the client's.
    updates: std.atomic.Value(u32) = .init(0),
    received: std.atomic.Value(usize) = .init(0),
    hash: std.hash.Wyhash = .init(0),
    thread: ?platform.Thread = null,

    fn start(self: *KeyUpdateServer) !void {
        const ctx = tls.SSL_CTX_new(tls.TLS_method()) orelse return error.NoContext;
        errdefer tls.SSL_CTX_free(ctx);
        if (tls.SSL_CTX_use_certificate_chain_file(ctx, net2.leaf_pem) != 1) return error.BadCertificate;
        if (tls.SSL_CTX_use_PrivateKey_file(ctx, net2.leaf_key, tls.SSL_FILETYPE_PEM) != 1) return error.BadKey;
        if (tls.SSL_CTX_set_min_proto_version(ctx, tls.TLS1_3_VERSION) != 1) return error.BadVersion;
        const fd = libc.socket(libc.AF.INET, libc.SOCK.STREAM, 0);
        if (fd < 0) return error.SocketFailed;
        errdefer _ = libc.close(fd);
        var address: libc.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
        if (libc.bind(fd, @ptrCast(&address), @sizeOf(libc.sockaddr.in)) != 0) return error.BindFailed;
        if (libc.listen(fd, 4) != 0) return error.ListenFailed;
        var bound: libc.sockaddr.in = undefined;
        var length: libc.socklen_t = @sizeOf(libc.sockaddr.in);
        if (libc.getsockname(fd, @ptrCast(&bound), &length) != 0) return error.SockNameFailed;
        self.* = .{ .listener = fd, .port = std.mem.bigToNative(u16, bound.port), .ctx = ctx };
        tls.SSL_CTX_set_msg_callback(ctx, onMessage);
        self.thread = try platform.spawnThread(.{ .name = .from("key-update") }, run, self);
    }

    fn deinit(self: *KeyUpdateServer) void {
        self.stop.store(true, .release);
        if (self.thread) |t| platform.joinThread(t);
        _ = libc.close(self.listener);
        tls.SSL_CTX_free(self.ctx);
    }

    /// The first byte of a handshake message is its type; 24 is KeyUpdate.
    fn onMessage(is_write: c_int, _: c_int, content_type: c_int, buf: ?*const anyopaque, len: usize, ssl: ?*tls.SSL, _: ?*anyopaque) callconv(.c) void {
        if (is_write != 0 or content_type != tls.SSL3_RT_HANDSHAKE or len == 0) return;
        const self: *KeyUpdateServer = @ptrCast(@alignCast(tls.SSL_get_ex_data(ssl, 0) orelse return));
        if (@as([*]const u8, @ptrCast(buf.?))[0] == 24) _ = self.updates.fetchAdd(1, .acq_rel);
    }

    fn run(context: ?*anyopaque) callconv(.c) void {
        const self: *KeyUpdateServer = @ptrCast(@alignCast(context.?));
        while (!self.stop.load(.acquire)) {
            var fds = [_]libc.pollfd{.{ .fd = self.listener, .events = libc.POLL.IN, .revents = 0 }};
            if (libc.poll(&fds, 1, 10) <= 0) continue;
            const fd = libc.accept(self.listener, null, null);
            if (fd < 0) continue;
            defer _ = libc.close(fd);
            // No thread of a test waits for ever: a client that says nothing
            // ends the read.
            const patience: libc.timeval = .{ .sec = 30, .usec = 0 };
            _ = libc.setsockopt(fd, libc.SOL.SOCKET, libc.SO.RCVTIMEO, &patience, @sizeOf(libc.timeval));
            self.serve(fd);
        }
    }

    fn serve(self: *KeyUpdateServer, fd: libc.fd_t) void {
        const ssl = tls.SSL_new(self.ctx) orelse return;
        defer tls.SSL_free(ssl);
        _ = tls.SSL_set_ex_data(ssl, 0, self);
        if (tls.SSL_set_fd(ssl, fd) != 1 or tls.SSL_accept(ssl) != 1) return tls.ERR_clear_error();
        var buffer: [16 * 1024]u8 = undefined;
        var len: usize = 0;
        const end = while (true) {
            if (std.mem.indexOf(u8, buffer[0..len], "\r\n\r\n")) |at| break at + 4;
            const n = tls.SSL_read(ssl, buffer[len..].ptr, @intCast(buffer.len - len));
            if (n <= 0) return tls.ERR_clear_error();
            len += @intCast(n);
        };
        var got: usize = len - end;
        self.hash.update(buffer[end..len]);
        var asked = false;
        while (got < upload_len) {
            if (!asked and got >= upload_len / 2) {
                asked = true;
                const interim = "HTTP/1.1 100 Continue\r\n\r\n";
                if (tls.SSL_key_update(ssl, tls.SSL_KEY_UPDATE_REQUESTED) != 1) return;
                if (tls.SSL_write(ssl, interim, interim.len) <= 0) return tls.ERR_clear_error();
            }
            const n = tls.SSL_read(ssl, &buffer, buffer.len);
            if (n <= 0) return tls.ERR_clear_error();
            got += @intCast(n);
            self.hash.update(buffer[0..@intCast(n)]);
        }
        self.received.store(got, .release);
        const answer = "HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\nok";
        _ = tls.SSL_write(ssl, answer, answer.len);
        _ = tls.SSL_shutdown(ssl);
    }
};

test "an upload goes on when the server changes its keys in the middle" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{});
    errdefer setup.deinit();
    var server: KeyUpdateServer = undefined;
    try server.start();
    const body = try makeBody(upload_len, 0);
    defer testing.allocator.free(body);
    var url_buf: [64]u8 = undefined;
    const request: NetworkRequest = .{
        .url = try std.fmt.bufPrint(&url_buf, "https://localhost:{d}/upload", .{server.port}),
        .method = "POST",
        .headers = &.{.{ .name = "content-type", .value = "text/plain" }},
        .body = body,
        .http_version = .http_2,
        .network = &setup.context,
        .cert_options = setup.context.certOptions(),
        .priority = .{},
    };
    var uploaded: Outcome = .{};
    {
        defer server.deinit();
        _ = try setup.page.start(testing.allocator, &request, Outcome.record, &uploaded);
        try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    }
    try uploaded.expectOk();
    try testing.expectEqual(@as(usize, upload_len), server.received.load(.acquire));
    try testing.expectEqual(std.hash.Wyhash.hash(0, body), server.hash.final());
    // The client changed its own in answer.
    try testing.expect(server.updates.load(.acquire) >= 1);
    try setup.finish();
}
