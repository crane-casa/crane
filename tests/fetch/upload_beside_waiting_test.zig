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
//! itself - for its window, for the handshake, or for a connection that takes
//! nothing (GitHub #1694). They count the thread's turns, one for each
//! wait, and no time.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const kit = @import("kit_curl_share");
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;
const net2 = @import("net2_h2_server.zig");
const NetworkRequest = @import("fetch").network.NetworkRequest;
const NetworkError = @import("fetch").network.NetworkError;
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
    try setup.expectAsleep(2, "while the upload had no window");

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

test "a request that waits beside an upload leaves the network thread asleep while the connection takes nothing" {
    // curl had such a request run again at once, for what the connection had
    // still to send, over and over until the server read on: on a Mac, where
    // a full socket refuses what it is given, that was a whole core. The poll
    // waits for the socket's room in any case.
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0 });
    errdefer setup.deinit();
    try openConnection(&setup);
    var waits: Outcome = .{};
    _ = try setup.get(&setup.page, server_file.held_prefix, &waits);
    // More than the two systems hold between them.
    const body = try makeBody(14 * 1024 * 1024, 0);
    defer testing.allocator.free(body);
    var stuck: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.stuck_prefix, body, &stuck);
    try setup.until("the server to stop reading", &setup, struct {
        fn stopped(s: *Setup) bool {
            return s.server.stuck.load(.acquire) == 1;
        }
    }.stopped);
    try setup.expectAsleep(2, "while the connection took nothing");

    // The connection ends, and the request that waited goes out on another.
    setup.server.release();
    setup.server.endConnections();
    try setup.until("the upload's end", &stuck, Outcome.arrived);
    // It ends with an error, also when the other request goes out again
    // before it is looked at (curl then gave it an answer without a status).
    try testing.expectEqual(@as(?NetworkError, NetworkError.EmptyResponse), stuck.err);
    try setup.until("the answer that took a while", &waits, Outcome.arrived);
    try waits.expectOk();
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
    // curl looks at a connection that is being made now and then.
    try setup.expectAsleep(4, "while the handshake waited");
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
        .priority = .{},
    };
    // The server keeps the upload's answer back, so that both wait at once.
    setup.server.answers_uploads.store(false, .release);
    var uploaded: Outcome = .{};
    _ = try setup.page.start(testing.allocator, &request, &.{ .network = &setup.context, .cert_options = setup.context.certOptions() }, Outcome.record, &uploaded);
    var other: Outcome = .{};
    var other_url: [160]u8 = undefined;
    request.url = try setup.server.url(&other_url, server_file.upload_prefix ++ "/other");
    _ = try setup.page.start(testing.allocator, &request, &.{ .network = &setup.context, .cert_options = setup.context.certOptions() }, Outcome.record, &other);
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

/// A server for one upload over HTTP/2 and TLS 1.3, over BoringSSL. It has
/// room for half of the body. Once that half has come it changes its keys and
/// asks the client to do so too (RFC 8446 4.6.3), and then makes room for the
/// rest: so the client has read the message before it may send again, and
/// changes its own keys before the next byte of the body.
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

    const half = upload_len / 2;

    /// The frames that it reads or writes, and their flags (RFC 9113 6).
    const data = 0x00;
    const headers = 0x01;
    const settings = 0x04;
    const window_update = 0x08;
    const end_stream = 0x01;
    const ack = 0x01;
    const end_headers = 0x04;

    fn start(self: *KeyUpdateServer) !void {
        const ctx = tls.SSL_CTX_new(tls.TLS_method()) orelse return error.NoContext;
        errdefer tls.SSL_CTX_free(ctx);
        if (tls.SSL_CTX_use_certificate_chain_file(ctx, net2.leaf_pem) != 1) return error.BadCertificate;
        if (tls.SSL_CTX_use_PrivateKey_file(ctx, net2.leaf_key, tls.SSL_FILETYPE_PEM) != 1) return error.BadKey;
        if (tls.SSL_CTX_set_min_proto_version(ctx, tls.TLS1_3_VERSION) != 1) return error.BadVersion;
        tls.SSL_CTX_set_alpn_select_cb(ctx, selectHttp2, null);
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

    /// Of the protocols that the client offers, HTTP/2.
    fn selectHttp2(_: ?*tls.SSL, out: [*c][*c]const u8, out_len: [*c]u8, in: [*c]const u8, in_len: c_uint, _: ?*anyopaque) callconv(.c) c_int {
        var at: usize = 0;
        while (at < in_len) : (at += 1 + in[at]) {
            if (!std.mem.eql(u8, in[at + 1 ..][0..in[at]], "h2")) continue;
            out.* = in + at + 1;
            out_len.* = in[at];
            return tls.SSL_TLSEXT_ERR_OK;
        }
        return tls.SSL_TLSEXT_ERR_ALERT_FATAL;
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
            if (!readable(self.listener)) continue;
            const fd = libc.accept(self.listener, null, null);
            if (fd < 0) continue;
            defer _ = libc.close(fd);
            // No thread of a test waits for ever: a client that says nothing
            // ends the read.
            const patience: libc.timeval = .{ .sec = 30, .usec = 0 };
            _ = libc.setsockopt(fd, libc.SOL.SOCKET, libc.SO.RCVTIMEO, &patience, @sizeOf(libc.timeval));
            const ssl = tls.SSL_new(self.ctx) orelse continue;
            defer tls.SSL_free(ssl);
            defer tls.ERR_clear_error();
            _ = tls.SSL_set_ex_data(ssl, 0, self);
            if (tls.SSL_set_fd(ssl, fd) != 1 or tls.SSL_accept(ssl) != 1) continue;
            self.serve(ssl) catch |err| {
                std.debug.print("the server that changes its keys: {t} after {d} bytes\n", .{ err, self.received.load(.acquire) });
                continue;
            };
            // The client has the answer before the connection goes: it closes
            // it itself, or the test is over.
            var rest: [256]u8 = undefined;
            while (!self.stop.load(.acquire)) {
                if (readable(fd) and tls.SSL_read(ssl, &rest, rest.len) <= 0) break;
            }
        }
    }

    fn readable(fd: libc.fd_t) bool {
        var fds = [_]libc.pollfd{.{ .fd = fd, .events = libc.POLL.IN, .revents = 0 }};
        return libc.poll(&fds, 1, 10) > 0;
    }

    fn serve(self: *KeyUpdateServer, ssl: *tls.SSL) !void {
        // A stream has room for half of the body (SETTINGS_INITIAL_WINDOW_SIZE,
        // RFC 9113 6.5.2), and the connection for more than all of it.
        try writeFrame(ssl, settings, 0, 0, &([_]u8{ 0, 4 } ++ number(half)));
        try writeFrame(ssl, window_update, 0, 0, &number(upload_len));
        var payload: [16 * 1024]u8 = undefined;
        // The client's preface (RFC 9113 3.4), and then its frames.
        try readAll(ssl, payload[0..24]);
        var got: usize = 0;
        while (true) {
            var head: [9]u8 = undefined;
            try readAll(ssl, &head);
            const len = std.mem.readInt(u24, head[0..3], .big);
            const kind = head[3];
            const flags = head[4];
            const stream = std.mem.readInt(u32, head[5..9], .big);
            if (len > payload.len) return error.FrameTooLong;
            try readAll(ssl, payload[0..len]);
            if (kind == settings and flags & ack == 0) try writeFrame(ssl, settings, ack, 0, "");
            if (kind != data) continue;
            got += len;
            self.hash.update(payload[0..len]);
            self.received.store(got, .release);
            if (got == half) {
                if (tls.SSL_key_update(ssl, tls.SSL_KEY_UPDATE_REQUESTED) != 1) return error.NoKeyUpdate;
                try writeFrame(ssl, window_update, 0, stream, &number(half));
            }
            if (flags & end_stream == 0) continue;
            // ":status: 200" is one byte: 8 of HPACK's static table (RFC 7541 A).
            try writeFrame(ssl, headers, end_headers, stream, &.{0x88});
            return writeFrame(ssl, data, end_stream, stream, "ok");
        }
    }

    fn number(value: u32) [4]u8 {
        return @bitCast(std.mem.nativeToBig(u32, value));
    }

    /// One frame (RFC 9113 4.1), in one TLS record.
    fn writeFrame(ssl: *tls.SSL, kind: u8, flags: u8, stream: u32, payload: []const u8) !void {
        var frame: [9 + 8]u8 = undefined;
        std.mem.writeInt(u24, frame[0..3], @intCast(payload.len), .big);
        frame[3] = kind;
        frame[4] = flags;
        frame[5..9].* = number(stream);
        @memcpy(frame[9..][0..payload.len], payload);
        const len: c_int = @intCast(9 + payload.len);
        if (tls.SSL_write(ssl, &frame, len) != len) return error.WriteFailed;
    }

    fn readAll(ssl: *tls.SSL, out: []u8) !void {
        var len: usize = 0;
        while (len < out.len) {
            const n = tls.SSL_read(ssl, out[len..].ptr, @intCast(out.len - len));
            if (n <= 0) return error.ReadFailed;
            len += @intCast(n);
        }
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
        .priority = .{},
    };
    var uploaded: Outcome = .{};
    {
        defer server.deinit();
        _ = try setup.page.start(testing.allocator, &request, &.{ .network = &setup.context, .cert_options = setup.context.certOptions() }, Outcome.record, &uploaded);
        try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    }
    try uploaded.expectOk();
    try testing.expectEqual(@as(usize, upload_len), server.received.load(.acquire));
    try testing.expectEqual(std.hash.Wyhash.hash(0, body), server.hash.final());
    // The client changed its own before it sent the rest.
    try testing.expectEqual(@as(u32, 1), server.updates.load(.acquire));
    try setup.finish();
}
