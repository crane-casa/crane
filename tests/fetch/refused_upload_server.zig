//! A loopback HTTPS server that refuses uploads over HTTP/2 before it takes
//! them (GitHub #1590): each upload's stream is ended with RST_STREAM the
//! first time - or the first few times - its path is asked for, for a reason
//! that lets a client send the request again (RFC 9113 8.7): REFUSED_STREAM,
//! on another connection, or HTTP_1_1_REQUIRED, over HTTP/1.1. It takes the
//! next one whole.
//!
//! When it refuses is the test's: before a byte of the body has come (a
//! stream's window is 0 then), in its middle (the window is one frame's
//! length, and has come), or with its last byte. It sends a few PINGs first,
//! each after the ACK of the one before, and refuses only then, so that no
//! test depends on who was faster. `gather` uploads are refused together, in
//! one write.
//!
//! It also ends a connection that has been kept, on the test's word, or as a
//! request for `unanswered_prefix` has come whole: TLS and TCP properly, with
//! nothing left unread, and with a GOAWAY before if the test wants one
//! (GitHub #1669). And it answers an upload for `early_prefix` before its
//! body is whole, whose rest it reads (GitHub #1670).
//!
//! TLS is mbedTLS's server side with the net2 fixtures' localhost
//! certificate, ALPN "h2" with "http/1.1" beside it, and HTTP/2 an nghttp2
//! server session per connection. A thread accepts; each connection has a
//! thread of its own, on a blocking socket that it waits on in short polls.

const std = @import("std");
const platform = @import("platform");
const clock = @import("clock");
const kit = @import("kit_curl_share");
const mbedtls = kit.trust.mbedtls;
const ng = kit.nghttp2;
const net2 = @import("net2_h2_server.zig");
const c = std.c;

pub const root_pem = net2.root_pem;

/// RFC 9113 7: the reasons that let a client send its request again.
pub const Reason = enum(u32) {
    refused_stream = 0x7,
    http_1_1_required = 0xd,
};

pub const When = enum { before_the_body, in_the_body, after_the_body };

/// A stream's window where an upload is refused in its middle: the length
/// of one DATA frame.
pub const middle: u32 = 16 * 1024;

const max_connections = 64;
const max_streams = 64;
const max_requests = 256;

/// nghttp2's, beside what kit/curl's WebSocket transport declares of it.
const PING: u8 = 0x06;
const SETTINGS_INITIAL_WINDOW_SIZE: i32 = 0x04;
extern fn nghttp2_submit_goaway(session: *ng.Session, flags: u8, last_stream_id: i32, error_code: u32, opaque_data: ?[*]const u8, len: usize) c_int;
extern fn nghttp2_submit_ping(session: *ng.Session, flags: u8, opaque_data: ?[*]const u8) c_int;
extern fn nghttp2_option_set_no_auto_window_update(option: *ng.Option, val: c_int) void;
extern fn nghttp2_session_consume(session: *ng.Session, stream_id: i32, size: usize) c_int;
extern fn nghttp2_session_consume_connection(session: *ng.Session, size: usize) c_int;

/// How long a connection's thread waits on its socket at a time before it
/// looks at what the test has asked.
const poll_slice_ms: c_int = 5;

/// A request as the server has it.
pub const Request = struct {
    /// The connection's number, in the order the server accepted them.
    connection: u32,
    /// Its HTTP/2 stream; 0 over HTTP/1.1.
    stream: i32 = 0,
    method_buf: [16]u8 = undefined,
    method_len: usize = 0,
    path_buf: [96]u8 = undefined,
    path_len: usize = 0,
    authority_buf: [96]u8 = undefined,
    authority_len: usize = 0,
    /// The body's bytes that came, and their hash.
    received: usize = 0,
    hash: std.hash.Wyhash = .init(0),
    /// It came whole.
    whole: bool = false,
    refused: bool = false,

    pub fn method(self: *const Request) []const u8 {
        return self.method_buf[0..self.method_len];
    }

    pub fn path(self: *const Request) []const u8 {
        return self.path_buf[0..self.path_len];
    }

    /// The host that it asks for.
    pub fn authority(self: *const Request) []const u8 {
        return self.authority_buf[0..self.authority_len];
    }

    pub fn digest(self: *const Request) u64 {
        var hash = self.hash;
        return hash.final();
    }

    fn add(self: *Request, name: []const u8, value: []const u8) void {
        if (std.mem.eql(u8, name, ":method")) {
            self.method_len = @min(value.len, self.method_buf.len);
            @memcpy(self.method_buf[0..self.method_len], value[0..self.method_len]);
        }
        if (std.mem.eql(u8, name, ":path")) {
            self.path_len = @min(value.len, self.path_buf.len);
            @memcpy(self.path_buf[0..self.path_len], value[0..self.path_len]);
        }
        if (std.mem.eql(u8, name, ":authority")) {
            self.authority_len = @min(value.len, self.authority_buf.len);
            @memcpy(self.authority_buf[0..self.authority_len], value[0..self.authority_len]);
        }
    }
};

/// The status of an answer to a request that no test asked for: whoever
/// hears it for an answer of its own says so.
pub const other_status = 203;

pub const Options = struct {
    reason: Reason = .refused_stream,
    when: When = .before_the_body,
    /// How often a path is refused before it is taken.
    times: u32 = 1,
    /// How many uploads are refused together.
    gather: u32 = 1,
    /// A connection's handshake is answered once the test releases it.
    holds_handshake: bool = false,
    /// The end of a connection is said over HTTP/2 first, with this for the
    /// last stream that was looked at; null: nothing is said.
    goaway: ?LastStream = null,
    /// The status of the answer to an upload for `early_prefix`.
    early_status: [:0]const u8 = "200",
    /// Its stream is ended after the answer, and its body not asked for
    /// (RST_STREAM with NO_ERROR).
    early_reset: bool = false,
    /// How often a request for `unanswered_prefix` gets the connection's end
    /// for an answer.
    unanswered: u32 = 1,
    /// How a connection ends that the server ends.
    ending: Ending = .said,

    /// What a GOAWAY says of the request whose arrival ends the connection.
    pub const LastStream = enum { looked_at, not_looked_at };

    pub const Ending = enum {
        /// TLS says so first (close_notify).
        said,
        /// TCP's end alone.
        unsaid,
        /// TCP's reset.
        reset,
    };
};

/// The paths the tests ask for: an upload's begins with `upload_prefix`, one
/// that waits for `release` with `held_prefix`, one whose first request gets
/// no answer but the connection's end with `unanswered_prefix`, an upload
/// that is answered before its body is whole with `early_prefix`, and one
/// after whose head the server reads nothing more of the connection with
/// `stuck_prefix`.
pub const upload_prefix = "/upload";
pub const held_prefix = "/held";
pub const unanswered_prefix = "/unanswered";
pub const early_prefix = "/early";
pub const stuck_prefix = "/stuck";

pub const Server = struct {
    allocator: std.mem.Allocator,
    options: Options,
    listener: c.fd_t = -1,
    port: u16 = 0,
    conf: mbedtls.mbedtls_ssl_config = undefined,
    cert: mbedtls.mbedtls_x509_crt = undefined,
    key: mbedtls.mbedtls_pk_context = undefined,
    random: std.Random.DefaultPrng = .init(0x7265667573),
    random_lock: std.Io.Mutex = .init,
    alpn: [3]?[*:0]const u8 = .{ "h2", "http/1.1", null },
    connections: [max_connections]?*Connection = @splat(null),
    connection_count: usize = 0,
    /// Requests for `held_prefix` are answered.
    released: std.atomic.Value(bool) = .init(false),
    /// Uploads that were taken are answered (else they wait).
    answers_uploads: std.atomic.Value(bool) = .init(true),
    /// Requests that no test asked for are answered too.
    answers_others: std.atomic.Value(bool) = .init(false),
    stop: std.atomic.Value(bool) = .init(false),
    accepted: std.atomic.Value(u32) = .init(0),
    /// Connections with a lower number are to end, and how many have ended by
    /// the server's own doing.
    ends_below: std.atomic.Value(u32) = .init(0),
    ended: std.atomic.Value(u32) = .init(0),
    /// Connections that are not read any more, for a request of
    /// `stuck_prefix`.
    stuck: std.atomic.Value(u32) = .init(0),
    /// RST_STREAMs sent to uploads.
    refusals: std.atomic.Value(u32) = .init(0),
    /// Uploads that came whole and were taken.
    taken: std.atomic.Value(u32) = .init(0),
    /// Requests for a path that no test asked for.
    others: std.atomic.Value(u32) = .init(0),
    /// Every request, in the order they came, behind `log_lock`: one that
    /// sleeps, since twenty connections' threads take it for each piece of a
    /// body, and may be more than the host has processors for.
    log_lock: std.Io.Mutex = .init,
    log: [max_requests]Request = undefined,
    log_len: usize = 0,
    thread: ?platform.Thread = null,

    pub fn start(allocator: std.mem.Allocator, options: Options) !*Server {
        _ = mbedtls.psa_crypto_init();
        const self = try allocator.create(Server);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .options = options };
        mbedtls.mbedtls_ssl_config_init(&self.conf);
        mbedtls.mbedtls_x509_crt_init(&self.cert);
        mbedtls.mbedtls_pk_init(&self.key);
        errdefer self.freeTls();
        var path: [std.Io.Dir.max_path_bytes:0]u8 = undefined;
        if (mbedtls.mbedtls_x509_crt_parse_file(&self.cert, try terminated(&path, net2.leaf_pem)) != 0) return error.BadCertificate;
        if (mbedtls.mbedtls_pk_parse_keyfile(&self.key, try terminated(&path, net2.leaf_key), null, rng, self) != 0) return error.BadKey;
        if (mbedtls.mbedtls_ssl_config_defaults(&self.conf, mbedtls.MBEDTLS_SSL_IS_SERVER, mbedtls.MBEDTLS_SSL_TRANSPORT_STREAM, mbedtls.MBEDTLS_SSL_PRESET_DEFAULT) != 0) return error.TlsConfig;
        mbedtls.mbedtls_ssl_conf_rng(&self.conf, rng, self);
        if (mbedtls.mbedtls_ssl_conf_own_cert(&self.conf, &self.cert, &self.key) != 0) return error.TlsConfig;
        if (mbedtls.mbedtls_ssl_conf_alpn_protocols(&self.conf, @ptrCast(&self.alpn)) != 0) return error.TlsConfig;

        const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
        if (fd < 0) return error.SocketFailed;
        errdefer _ = c.close(fd);
        var address: c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
        if (c.bind(fd, @ptrCast(&address), @sizeOf(c.sockaddr.in)) != 0) return error.BindFailed;
        if (c.listen(fd, 128) != 0) return error.ListenFailed;
        var bound: c.sockaddr.in = undefined;
        var length: c.socklen_t = @sizeOf(c.sockaddr.in);
        if (c.getsockname(fd, @ptrCast(&bound), &length) != 0) return error.SockNameFailed;
        self.listener = fd;
        self.port = std.mem.bigToNative(u16, bound.port);
        self.thread = try platform.spawnThread(.{ .name = .from("refusing-accept") }, acceptLoop, self);
        return self;
    }

    /// The URL of `path` on this server, by the name its certificate holds.
    pub fn url(self: *const Server, buffer: []u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "https://localhost:{d}{s}", .{ self.port, path });
    }

    /// Answer the requests for `held_prefix`.
    pub fn release(self: *Server) void {
        self.released.store(true, .release);
    }

    /// End every connection there is, once nothing of it is left to read.
    pub fn endConnections(self: *Server) void {
        self.ends_below.store(self.accepted.load(.acquire), .release);
    }

    /// The upload of `path` that was taken, if it has come whole.
    pub fn takenUpload(self: *Server, path: []const u8) ?Request {
        self.lock();
        defer self.unlock();
        for (self.log[0..self.log_len]) |*request| {
            if (request.whole and !request.refused and std.mem.eql(u8, request.path(), path)) return request.*;
        }
        return null;
    }

    /// How many requests for `path` have come.
    pub fn asked(self: *Server, path: []const u8) u32 {
        self.lock();
        defer self.unlock();
        var n: u32 = 0;
        for (self.log[0..self.log_len]) |*request| {
            if (std.mem.eql(u8, request.path(), path)) n += 1;
        }
        return n;
    }

    /// How many requests have come, for whatever path.
    pub fn requests(self: *Server) usize {
        self.lock();
        defer self.unlock();
        return self.log_len;
    }

    /// A copy of the first request that no test asked for.
    pub fn firstOther(self: *Server) ?Request {
        self.lock();
        defer self.unlock();
        for (self.log[0..self.log_len]) |*request| if (isOther(request.path())) return request.*;
        return null;
    }

    pub fn deinit(self: *Server) void {
        self.stop.store(true, .release);
        if (self.thread) |t| platform.joinThread(t);
        for (self.connections[0..self.connection_count]) |slot| if (slot) |conn| {
            if (conn.thread) |t| platform.joinThread(t);
            self.allocator.destroy(conn);
        };
        _ = c.close(self.listener);
        self.freeTls();
        self.allocator.destroy(self);
    }

    fn freeTls(self: *Server) void {
        mbedtls.mbedtls_ssl_config_free(&self.conf);
        mbedtls.mbedtls_x509_crt_free(&self.cert);
        mbedtls.mbedtls_pk_free(&self.key);
    }

    fn lock(self: *Server) void {
        std.Io.Threaded.mutexLockUncancelable(&self.log_lock);
    }

    fn unlock(self: *Server) void {
        std.Io.Threaded.mutexUnlock(&self.log_lock);
    }

    /// A new request's place in the log; null once it is full.
    fn note(self: *Server, connection: u32, stream: i32) ?*Request {
        self.lock();
        defer self.unlock();
        if (self.log_len == max_requests) return null;
        const request = &self.log[self.log_len];
        request.* = .{ .connection = connection, .stream = stream };
        self.log_len += 1;
        return request;
    }

    /// Whether the upload of `request`'s path has been refused as often as
    /// it is to be.
    fn takes(self: *Server, request: *const Request) bool {
        self.lock();
        defer self.unlock();
        var refused: u32 = 0;
        for (self.log[0..self.log_len]) |*earlier| {
            if (earlier != request and earlier.refused and std.mem.eql(u8, earlier.path(), request.path())) refused += 1;
        }
        return refused >= self.options.times;
    }

    fn acceptLoop(context: ?*anyopaque) callconv(.c) void {
        const self: *Server = @ptrCast(@alignCast(context.?));
        while (!self.stop.load(.acquire)) {
            if (!ready(self.listener, c.POLL.IN, poll_slice_ms)) continue;
            const fd = c.accept(self.listener, null, null);
            if (fd < 0) continue;
            const number = self.accepted.fetchAdd(1, .acq_rel);
            if (self.connection_count == max_connections) {
                _ = c.close(fd);
                continue;
            }
            const conn = self.allocator.create(Connection) catch {
                _ = c.close(fd);
                continue;
            };
            conn.* = .{ .server = self, .number = number, .fd = fd };
            self.connections[self.connection_count] = conn;
            self.connection_count += 1;
            conn.thread = platform.spawnThread(.{ .name = .from("refusing-conn") }, Connection.run, conn) catch blk: {
                _ = c.close(fd);
                break :blk null;
            };
        }
    }
};

fn isUpload(path: []const u8) bool {
    return std.mem.startsWith(u8, path, upload_prefix);
}

fn isHeld(path: []const u8) bool {
    return std.mem.startsWith(u8, path, held_prefix);
}

fn isUnanswered(path: []const u8) bool {
    return std.mem.startsWith(u8, path, unanswered_prefix);
}

fn isEarly(path: []const u8) bool {
    return std.mem.startsWith(u8, path, early_prefix);
}

fn isStuck(path: []const u8) bool {
    return std.mem.startsWith(u8, path, stuck_prefix);
}

/// A path that no test asks for: every one of theirs has a name.
fn isOther(path: []const u8) bool {
    return path.len <= 1;
}

const Stream = struct {
    id: i32,
    request: *Request,
    state: enum {
        /// Its head has not come whole, and may come in parts: what it asks
        /// for is not known yet.
        arriving,
        /// An upload that will be refused, whose moment has not come.
        to_refuse,
        /// It waits for the uploads that are refused with it.
        gathered,
        /// An upload that is being taken.
        taking,
        /// An upload whose answer goes out now, before its body is whole.
        early,
        /// Its answer has gone out: what comes of its body is read.
        answered,
        /// To be answered once the test lets it.
        to_answer,
        over,
    },
};

const Connection = struct {
    server: *Server,
    number: u32,
    fd: c.fd_t,
    thread: ?platform.Thread = null,
    ssl: mbedtls.mbedtls_ssl_context = undefined,
    session: ?*ng.Session = null,
    streams: [max_streams]Stream = undefined,
    stream_count: usize = 0,
    /// PINGs still to be answered before the gathered uploads are refused;
    /// null while none are.
    rounds: ?u32 = null,
    /// The connection is over as soon as nothing is left to read: a request
    /// that gets no answer has come, or the test has said so.
    ending: bool = false,
    /// The server has room for a whole body, and will not read it.
    stuck: bool = false,

    /// PINGs before a refusal: a client reads each on a turn of its own, and
    /// sends on each turn what it still can.
    const settle_rounds = 5;

    fn run(context: ?*anyopaque) callconv(.c) void {
        const self: *Connection = @ptrCast(@alignCast(context.?));
        defer {
            _ = c.close(self.fd);
            if (self.ending) _ = self.server.ended.fetchAdd(1, .acq_rel);
        }
        mbedtls.mbedtls_ssl_init(&self.ssl);
        defer mbedtls.mbedtls_ssl_free(&self.ssl);
        if (mbedtls.mbedtls_ssl_setup(&self.ssl, &self.server.conf) != 0) return;
        mbedtls.mbedtls_ssl_set_bio(&self.ssl, self, send, recv, null);
        while (self.server.options.holds_handshake and !self.server.released.load(.acquire)) {
            if (self.over()) return;
            clock.sleep(poll_slice_ms * std.time.ns_per_ms);
        }
        while (true) {
            const r = mbedtls.mbedtls_ssl_handshake(&self.ssl);
            if (r == 0) break;
            if (r != mbedtls.MBEDTLS_ERR_SSL_WANT_READ and r != mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) return;
            if (self.over()) return;
        }
        const alpn = mbedtls.mbedtls_ssl_get_alpn_protocol(&self.ssl);
        if (alpn != null and std.mem.eql(u8, std.mem.span(alpn), "h2")) self.serveH2() else self.serveH1();
        if (self.ending) switch (self.server.options.ending) {
            .said => while (true) {
                const r = mbedtls.mbedtls_ssl_close_notify(&self.ssl);
                if (r != mbedtls.MBEDTLS_ERR_SSL_WANT_READ and r != mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) break;
                if (self.over()) break;
            },
            .unsaid => {},
            .reset => {
                const at_once: std.posix.linger = .{ .onoff = 1, .linger = 0 };
                std.posix.setsockopt(self.fd, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&at_once)) catch {};
            },
        };
    }

    /// Whether the connection is to end now; it does once nothing is left to
    /// read, so that its end is no reset.
    fn mustEnd(self: *Connection) bool {
        if (self.number < self.server.ends_below.load(.acquire)) self.ending = true;
        return self.ending;
    }

    fn over(self: *const Connection) bool {
        return self.server.stop.load(.acquire);
    }

    /// Whether TLS has bytes, or the socket becomes readable within a slice.
    fn readable(self: *Connection) bool {
        return mbedtls.mbedtls_ssl_get_bytes_avail(&self.ssl) > 0 or ready(self.fd, c.POLL.IN, poll_slice_ms);
    }

    fn serveH2(self: *Connection) void {
        var callbacks: ?*ng.Callbacks = null;
        if (ng.nghttp2_session_callbacks_new(&callbacks) != 0) return;
        ng.nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks.?, onFrameRecv);
        ng.nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks.?, onDataChunkRecv);
        ng.nghttp2_session_callbacks_set_on_header_callback(callbacks.?, onHeader);
        var option: ?*ng.Option = null;
        if (ng.nghttp2_option_new(&option) != 0) {
            ng.nghttp2_session_callbacks_del(callbacks.?);
            return;
        }
        // An upload that will be refused gets no room for more of its body.
        nghttp2_option_set_no_auto_window_update(option.?, 1);
        const made = ng.nghttp2_session_server_new2(&self.session, callbacks.?, self, option);
        ng.nghttp2_option_del(option.?);
        ng.nghttp2_session_callbacks_del(callbacks.?);
        if (made != 0) return;
        defer ng.nghttp2_session_del(self.session.?);
        const session = self.session.?;
        const settings = [_]ng.SettingsEntry{.{ .settings_id = SETTINGS_INITIAL_WINDOW_SIZE, .value = switch (self.server.options.when) {
            .before_the_body => 0,
            .in_the_body => middle,
            .after_the_body => 65535,
        } }};
        if (ng.nghttp2_submit_settings(session, ng.FLAG_NONE, &settings, settings.len) != 0) return;
        // The connection's window never holds a stream back.
        if (ng.nghttp2_session_set_local_window_size(session, ng.FLAG_NONE, 0, 16 * 1024 * 1024) != 0) return;
        var buffer: [16384]u8 = undefined;
        var said_goaway = false;
        while (!self.over()) {
            self.act();
            if (self.mustEnd() and !said_goaway) if (self.server.options.goaway) |last| {
                said_goaway = true;
                const newest = if (self.stream_count == 0) 0 else self.streams[self.stream_count - 1].id;
                _ = nghttp2_submit_goaway(session, ng.FLAG_NONE, switch (last) {
                    .looked_at => newest,
                    .not_looked_at => newest - 2,
                }, 0, null, 0);
            };
            while (true) {
                var data: [*]const u8 = undefined;
                const n = ng.nghttp2_session_mem_send2(session, &data);
                if (n < 0) return;
                if (n == 0) break;
                if (!self.writeAll(data[0..@intCast(n)])) return;
            }
            self.afterAnswers();
            if (self.stuck) return self.endUnread();
            if (self.ending and !self.readable()) return;
            if (self.readable()) {
                const r = mbedtls.mbedtls_ssl_read(&self.ssl, &buffer, buffer.len);
                if (r == mbedtls.MBEDTLS_ERR_SSL_WANT_READ or r == mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) continue;
                if (r <= 0) return;
                if (ng.nghttp2_session_mem_recv2(session, &buffer, @intCast(r)) < 0) return;
            }
        }
    }

    /// Refuse what is to be refused now, and answer what may be answered.
    fn act(self: *Connection) void {
        const session = self.session.?;
        const streams = self.streams[0..self.stream_count];
        if (self.rounds) |left| {
            if (left == 0) {
                for (streams) |*stream| if (stream.state == .gathered) {
                    _ = ng.nghttp2_submit_rst_stream(session, ng.FLAG_NONE, stream.id, @backingInt(self.server.options.reason));
                    stream.state = .over;
                    self.server.lock();
                    stream.request.refused = true;
                    self.server.unlock();
                    _ = self.server.refusals.fetchAdd(1, .acq_rel);
                };
                self.rounds = null;
            }
        } else {
            var gathered: usize = 0;
            for (streams) |*stream| {
                if (stream.state == .gathered) gathered += 1;
            }
            if (gathered >= self.server.options.gather) {
                self.rounds = settle_rounds;
                _ = nghttp2_submit_ping(session, ng.FLAG_NONE, null);
            }
        }
        for (streams) |*stream| if (stream.state == .early) {
            const fields = [_]ng.Nv{ .of(":status", self.server.options.early_status), .of("content-length", "2") };
            const provider: ng.DataProvider = .{ .source = .{ .ptr = null }, .read_callback = readOk };
            _ = ng.nghttp2_submit_response2(session, stream.id, &fields, fields.len, &provider);
        };
        for (streams) |*stream| if (stream.state == .to_answer) {
            const path = stream.request.path();
            const may = if (isUpload(path)) self.server.answers_uploads.load(.acquire) else if (isHeld(path)) self.server.released.load(.acquire) else if (isOther(path)) self.server.answers_others.load(.acquire) else true;
            if (!may) continue;
            const fields = [_]ng.Nv{ .of(":status", if (isOther(path)) std.fmt.comptimePrint("{d}", .{other_status}) else "200"), .of("content-length", "2") };
            const provider: ng.DataProvider = .{ .source = .{ .ptr = null }, .read_callback = readOk };
            _ = ng.nghttp2_submit_response2(session, stream.id, &fields, fields.len, &provider);
            stream.state = .over;
        };
    }

    /// Reads nothing more. Once the connection is to end, its end is said;
    /// it stays open until the test is over, since closing it with what is
    /// unread would reset it.
    fn endUnread(self: *Connection) void {
        _ = self.server.stuck.fetchAdd(1, .acq_rel);
        while (!self.mustEnd()) {
            if (self.over()) return;
            clock.sleep(poll_slice_ms * std.time.ns_per_ms);
        }
        while (true) {
            const r = mbedtls.mbedtls_ssl_close_notify(&self.ssl);
            if (r != mbedtls.MBEDTLS_ERR_SSL_WANT_READ and r != mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) break;
        }
        _ = c.shutdown(self.fd, c.SHUT.WR);
        self.ending = false;
        _ = self.server.ended.fetchAdd(1, .acq_rel);
        while (!self.over()) clock.sleep(poll_slice_ms * std.time.ns_per_ms);
    }

    /// The whole answer to an upload has gone out before its body was asked
    /// for: now the client has room for the rest of it, or no need to send it.
    fn afterAnswers(self: *Connection) void {
        for (self.streams[0..self.stream_count]) |*stream| if (stream.state == .early) {
            stream.state = .answered;
            if (self.server.options.early_reset) {
                _ = ng.nghttp2_submit_rst_stream(self.session.?, ng.FLAG_NONE, stream.id, 0);
            } else _ = ng.nghttp2_session_set_local_window_size(self.session.?, ng.FLAG_NONE, stream.id, 8 * 1024 * 1024);
        };
    }

    fn streamOf(self: *Connection, id: i32) ?*Stream {
        for (self.streams[0..self.stream_count]) |*stream| if (stream.id == id) return stream;
        return null;
    }

    fn onHeader(_: *ng.Session, frame: *const ng.FrameHd, name: [*]const u8, namelen: usize, value: [*]const u8, valuelen: usize, _: u8, user_data: ?*anyopaque) callconv(.c) c_int {
        const self: *Connection = @ptrCast(@alignCast(user_data.?));
        const stream = self.streamOf(frame.stream_id) orelse new: {
            if (self.stream_count == max_streams) {
                // The ones that are over make room.
                var kept: usize = 0;
                for (self.streams[0..self.stream_count]) |old| if (old.state != .over) {
                    self.streams[kept] = old;
                    kept += 1;
                };
                self.stream_count = kept;
                if (kept == max_streams) return ng.ERR_CALLBACK_FAILURE;
            }
            const request = self.server.note(self.number, frame.stream_id) orelse return ng.ERR_CALLBACK_FAILURE;
            const made = &self.streams[self.stream_count];
            made.* = .{ .id = frame.stream_id, .request = request, .state = .arriving };
            self.stream_count += 1;
            break :new made;
        };
        self.server.lock();
        defer self.server.unlock();
        stream.request.add(name[0..namelen], value[0..valuelen]);
        return 0;
    }

    fn onFrameRecv(session: *ng.Session, frame: *const ng.FrameHd, user_data: ?*anyopaque) callconv(.c) c_int {
        const self: *Connection = @ptrCast(@alignCast(user_data.?));
        if (frame.type == PING and frame.flags & ng.FLAG_ACK != 0) {
            if (self.rounds) |left| if (left > 0) {
                self.rounds = left - 1;
                if (left > 1) _ = nghttp2_submit_ping(session, ng.FLAG_NONE, null);
            };
            return 0;
        }
        const ends = frame.flags & ng.FLAG_END_STREAM != 0;
        if (frame.type == ng.HEADERS) {
            const stream = self.streamOf(frame.stream_id) orelse return 0;
            if (isOther(stream.request.path())) _ = self.server.others.fetchAdd(1, .acq_rel);
            if (isStuck(stream.request.path())) {
                stream.state = .taking;
                _ = ng.nghttp2_session_set_local_window_size(session, ng.FLAG_NONE, stream.id, 16 * 1024 * 1024);
                self.stuck = true;
            } else if (isEarly(stream.request.path())) {
                stream.state = .early;
            } else if (isUnanswered(stream.request.path())) {
                stream.state = if (self.server.asked(stream.request.path()) <= self.server.options.unanswered) .answered else .taking;
            } else if (!isUpload(stream.request.path())) {
                stream.state = .to_answer;
            } else if (self.server.takes(stream.request)) {
                stream.state = .taking;
                // Room for the whole body.
                _ = ng.nghttp2_session_set_local_window_size(session, ng.FLAG_NONE, stream.id, 8 * 1024 * 1024);
            } else stream.state = if (self.server.options.when == .before_the_body) .gathered else .to_refuse;
            if (ends) self.finished(stream);
            return 0;
        }
        if (frame.type == ng.DATA and ends) if (self.streamOf(frame.stream_id)) |stream| self.finished(stream);
        return 0;
    }

    /// The last byte of `stream`'s request has come.
    fn finished(self: *Connection, stream: *Stream) void {
        self.server.lock();
        stream.request.whole = true;
        self.server.unlock();
        switch (stream.state) {
            .to_refuse => stream.state = .gathered,
            .taking => {
                stream.state = .to_answer;
                _ = self.server.taken.fetchAdd(1, .acq_rel);
            },
            .answered => {
                // Its answer went out before, or it gets none.
                if (isUnanswered(stream.request.path())) self.ending = true;
                stream.state = .over;
            },
            .arriving, .gathered, .to_answer, .early, .over => {},
        }
    }

    fn onDataChunkRecv(session: *ng.Session, _: u8, stream_id: i32, data: [*]const u8, len: usize, user_data: ?*anyopaque) callconv(.c) c_int {
        const self: *Connection = @ptrCast(@alignCast(user_data.?));
        const stream = self.streamOf(stream_id) orelse {
            _ = nghttp2_session_consume_connection(session, len);
            return 0;
        };
        self.server.lock();
        stream.request.received += len;
        stream.request.hash.update(data[0..len]);
        self.server.unlock();
        if (stream.state == .taking or self.server.options.when == .after_the_body) {
            _ = nghttp2_session_consume(session, stream_id, len);
            return 0;
        }
        _ = nghttp2_session_consume_connection(session, len);
        if (stream.state == .to_refuse and stream.request.received >= middle) stream.state = .gathered;
        return 0;
    }

    fn readOk(_: *ng.Session, _: i32, buf: [*]u8, length: usize, flags: *u32, _: *ng.DataSource, _: ?*anyopaque) callconv(.c) isize {
        const n = @min(length, 2);
        @memcpy(buf[0..n], "ok"[0..n]);
        flags.* |= ng.DATA_FLAG_EOF;
        return @intCast(n);
    }

    /// HTTP/1.1: one request after the other, each with the body that its
    /// content-length says.
    fn serveH1(self: *Connection) void {
        var buffer: [32 * 1024]u8 = undefined;
        var len: usize = 0;
        while (!self.over()) {
            const end = std.mem.indexOf(u8, buffer[0..len], "\r\n\r\n") orelse {
                if (len == buffer.len) return;
                len += self.read(buffer[len..]) orelse return;
                continue;
            };
            const request = self.server.note(self.number, 0) orelse return;
            var body_len: usize = 0;
            {
                self.server.lock();
                defer self.server.unlock();
                var lines = std.mem.splitSequence(u8, buffer[0..end], "\r\n");
                var words = std.mem.splitScalar(u8, lines.next() orelse "", ' ');
                request.add(":method", words.next() orelse "");
                request.add(":path", words.next() orelse "");
                while (lines.next()) |line| {
                    const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
                    if (!std.ascii.eqlIgnoreCase(line[0..colon], "content-length")) continue;
                    body_len = std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " \t"), 10) catch return;
                }
            }
            if (isOther(request.path())) _ = self.server.others.fetchAdd(1, .acq_rel);
            // What came after the head is the body's first part, or the next
            // request's.
            var rest = buffer[end + 4 .. len];
            var left = body_len;
            while (true) {
                const n = @min(left, rest.len);
                self.server.lock();
                request.received += n;
                request.hash.update(rest[0..n]);
                self.server.unlock();
                left -= n;
                if (left == 0) {
                    std.mem.copyForwards(u8, buffer[0 .. rest.len - n], rest[n..]);
                    len = rest.len - n;
                    break;
                }
                rest = buffer[0 .. self.read(&buffer) orelse return];
            }
            self.server.lock();
            request.whole = true;
            self.server.unlock();
            if (isUnanswered(request.path()) and self.server.asked(request.path()) <= self.server.options.unanswered) {
                self.ending = true;
                return;
            }
            if (isUpload(request.path())) _ = self.server.taken.fetchAdd(1, .acq_rel);
            while (isUpload(request.path()) and !self.server.answers_uploads.load(.acquire)) {
                if (self.over()) return;
                clock.sleep(poll_slice_ms * std.time.ns_per_ms);
            }
            if (!self.writeAll("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok")) return;
        }
    }

    /// The next bytes; null at the connection's end or the server's.
    fn read(self: *Connection, into: []u8) ?usize {
        while (!self.over()) {
            if (!self.readable()) {
                if (self.mustEnd()) return null;
                continue;
            }
            const r = mbedtls.mbedtls_ssl_read(&self.ssl, into.ptr, into.len);
            if (r == mbedtls.MBEDTLS_ERR_SSL_WANT_READ or r == mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) continue;
            return if (r <= 0) null else @intCast(r);
        }
        return null;
    }

    fn writeAll(self: *Connection, bytes: []const u8) bool {
        var at: usize = 0;
        while (at < bytes.len) {
            if (self.over()) return false;
            const r = mbedtls.mbedtls_ssl_write(&self.ssl, bytes[at..].ptr, bytes.len - at);
            if (r == mbedtls.MBEDTLS_ERR_SSL_WANT_READ or r == mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE) continue;
            if (r <= 0) return false;
            at += @intCast(r);
        }
        return true;
    }

    /// mbedTLS's BIO over the socket: a write waits for room a slice at a
    /// time (WANT_WRITE between slices, so the server's stop is seen). One to
    /// a client that has gone fails: the test runner's process takes no
    /// SIGPIPE (tests/test_runner/runner.zig).
    fn send(context: ?*anyopaque, buf: [*c]const u8, len: usize) callconv(.c) c_int {
        const self: *Connection = @ptrCast(@alignCast(context.?));
        if (!ready(self.fd, c.POLL.OUT, poll_slice_ms)) return mbedtls.MBEDTLS_ERR_SSL_WANT_WRITE;
        const n = c.write(self.fd, buf, len);
        if (n < 0) return mbedtls.MBEDTLS_ERR_SSL_INTERNAL_ERROR;
        return @intCast(n);
    }

    fn recv(context: ?*anyopaque, buf: [*c]u8, len: usize) callconv(.c) c_int {
        const self: *Connection = @ptrCast(@alignCast(context.?));
        if (!ready(self.fd, c.POLL.IN, poll_slice_ms)) return mbedtls.MBEDTLS_ERR_SSL_WANT_READ;
        const n = c.read(self.fd, buf, len);
        if (n < 0) return mbedtls.MBEDTLS_ERR_SSL_INTERNAL_ERROR;
        return @intCast(n);
    }
};

fn ready(fd: c.fd_t, events: i16, timeout_ms: c_int) bool {
    var fds = [_]c.pollfd{.{ .fd = fd, .events = events, .revents = 0 }};
    return c.poll(&fds, 1, timeout_ms) > 0;
}

/// mbedTLS's random callback, from the server's seeded stream (a test's keys
/// need not be secret), behind a lock: every connection's thread draws from
/// it.
fn rng(context: ?*anyopaque, out: [*c]u8, len: usize) callconv(.c) c_int {
    const self: *Server = @ptrCast(@alignCast(context.?));
    std.Io.Threaded.mutexLockUncancelable(&self.random_lock);
    defer std.Io.Threaded.mutexUnlock(&self.random_lock);
    self.random.fill(out[0..len]);
    return 0;
}

fn terminated(buffer: *[std.Io.Dir.max_path_bytes:0]u8, path: []const u8) ![*:0]const u8 {
    if (path.len >= buffer.len) return error.NameTooLong;
    @memcpy(buffer[0..path.len], path);
    buffer[path.len] = 0;
    return buffer[0..path.len :0];
}
