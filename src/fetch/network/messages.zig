//! What a page's process and the browser's say to each other of the network
//! (GitHub #691): the browser's process has it - connections, proxies,
//! certificates - and a page's asks. `NetworkChannel` (channel.zig) is the end in
//! the page's process, `NetworkRelay` (relay.zig) the one in the browser's.
//!
//! A TRANSFER has a number that the page's process gives, never the same twice.
//!
//!   page                                  browser
//!   start (the request; its body,         looks whether it may be sent
//!     or the first piece of it)             (`Relay.refusal`), and sends it
//!   more_body, until it is whole
//!                                         head, as soon as it is there
//!                                         data, a piece of the body, decoded
//!   taken, how much of that is read       reads on once enough is
//!   cancel: nothing more is wanted
//!                                         end, once, the last word
//!                                         (whole: all three, of a small answer)
//!   decided, where the head said that
//!     its store waits for it
//!   told, where the head said that
//!     DevTools waits for it
//!   later: a request that the page       keeps it, and sends it should the page's
//!     has put off (fetchLater()), or       process go before it has sent it itself,
//!     that waits for its preflight         or taken it back (cancel)
//!
//! A WebSocket's messages are in `Socket`: the same, with frames both ways.
//!
//! How much of a body is under way - sent, and not said to be taken - is bounded
//! (`scheduler.max_buffered`), as in one process: a page that does not read holds
//! its server back, and no memory. Nothing else says that a reader stands still.
//!
//! Chrome's network service is asked so by its renderers (services/network/public/
//! mojom/url_loader.mojom: CreateLoaderAndStart, URLLoaderClient::
//! OnReceiveResponse, OnComplete), with a data pipe for the body; Firefox's
//! parent process through PHttpChannel (netwerk/protocol/http/PHttpChannel.ipdl,
//! OnStartRequest, OnTransportAndData, OnStopRequest, and SendBytesRead for how much
//! is taken); WebKit's networking process through NetworkConnectionToWebProcess and
//! WebResourceLoader (Source/WebKit/WebProcess/Network). Messages alone here, and
//! no shared memory: a body's bytes are copied into the system and out of it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const backend = @import("backend.zig");
const cookies = @import("../algorithms/cookies.zig");
const NetworkRequest = backend.NetworkRequest;
const NetworkResponse = backend.NetworkResponse;
const NetworkError = backend.NetworkError;

/// How a transfer is called.
pub const Id = u64;

/// How much of a body one message has at most, either way.
pub const piece_len: usize = 64 * 1024;

pub const FromPage = union(enum) {
    start: Start,
    more_body: Piece,
    /// Not a request, but what one will need, made before the page asks for it (`NetworkRequest.early`).
    early: Early,
    /// How many bytes of the body the page has read since it last said so.
    taken: struct { id: Id, bytes: u64 },
    cancel: Id,
    /// HTTP fetch has let the response through, or not, whose store waits for that
    /// (`Head.held_store`).
    decided: struct { id: Id, keep: bool },
    /// The answer that asks for a password (`Head.untold`) is the page's, and DevTools hears of
    /// it; or a client has given one, and it is nobody's.
    told: struct { id: Id, is_told: bool },
    /// What a CORS preflight of `origin` to `url` allowed is forgotten: the request that it
    /// was for has failed (main fetch 12).
    forget_preflight: struct { partition: []const u8, origin: []const u8, url: []const u8 },
    /// Whether one to `url` that `ask` stands for is not needed, as an earlier one allowed that
    /// (`NetworkChannel.remembersPreflight`). A call, which a `bool` answers.
    remembers_preflight: struct { url: []const u8, ask: NetworkRequest.PreflightAsk },
    icon: Icon,
    socket: Socket.Ask,
    later: Later,

    pub const Early = struct {
        what: enum { connection, lookup },
        url: []const u8,
        connection_key: Request.ConnectionKey,
        reach: Request.Reach,

        /// BORROWED from `self`.
        pub fn asked(self: *const Early) NetworkRequest {
            return .{
                .url = self.url,
                .method = "GET",
                .headers = &.{},
                .body = null,
                .http_version = .http_2,
                .connection_key = .{ .partition = self.connection_key.partition, .credentials = self.connection_key.credentials },
                .reach = .{ .local = self.reach.local, .loopback = self.reach.loopback, .named = self.reach.named },
                .early = switch (self.what) {
                    .connection => .connection,
                    .lookup => .lookup,
                },
            };
        }
    };

    pub const Start = struct {
        id: Id,
        /// `body` is its beginning, or all of it (`body_len`).
        request: Request,
        body_len: u64,
    };
    pub const Piece = struct { id: Id, bytes: []const u8 };

    /// A request that the page is to send later, as it would go out now (algorithms/put_off.zig).
    pub const Later = struct {
        /// The next of the transfers' numbers.
        id: Id,
        /// With its whole body.
        request: Request,
        /// The CORS preflight that goes before it, where it needs one.
        preflight: ?Request,
        /// The transfer that is this preflight, where that has gone out already. 0: none.
        behind: Id,
    };

    /// Of the icon at `url`, for a page below the site `site` (missing_icons.zig): it was not
    /// there, or is asked for once more. And as calls, which a `bool` answers: whether it is known
    /// that it is not there; and whether a client of the browser's has been told so (`tells`), who
    /// is after this, in whatever browser context (NetworkRelay.Watcher.icon_told) - `tells_again`:
    /// a page was loaded past the cache.
    pub const Icon = struct {
        what: What,
        site: []const u8,
        url: []const u8,

        pub const What = enum { missing, again, is_missing, tells, tells_again };
    };

    /// Whether the page waits for an answer.
    pub fn isCall(self: *const FromPage) bool {
        return switch (self.*) {
            .remembers_preflight => true,
            .icon => |*its| switch (its.what) {
                .missing, .again => false,
                .is_missing, .tells, .tells_again => true,
            },
            else => false,
        };
    }
};

pub const FromBrowser = union(enum) {
    news: News,
    socket: Socket.News,

    /// What there is of an answer that the page was not told of yet, all of it at once: its
    /// agent hears in one turn what came together, as it does in one process, and one message
    /// wakes its process once.
    pub const News = struct {
        id: Id,
        /// Once, with the first.
        head: ?Head = null,
        /// How many bytes of the body have arrived so far, before their content
        /// codings were undone (HTTP-network fetch 18.1.1.1.8).
        encoded: u64 = 0,
        /// With the last.
        end: ?End = null,
        /// More of the body, `piece_len` at most: one that is longer takes more messages. The last here: it goes out from where it stands
        /// (Channel.tellSoonWith).
        bytes: []const u8 = "",
    };

    pub const End = struct {
        result: NetworkError!void,
        /// The monotonic clock, which all processes of a machine share.
        at_ns: u64,
        requests_sent: u32,
        /// It went through a proxy, whose failures are not the server's.
        by_proxy: bool,
        /// `scheduler.StreamClient.Ended.framing`.
        framing: u64,
    };
};

/// A WebSocket's (sockets.zig): its number is one of the transfers'.
pub const Socket = struct {
    pub const Ask = union(enum) {
        open: Open,
        /// The next piece of a frame.
        frame: struct { id: Id, kind: platform.WebSocketFrameKind, bytes: []const u8, is_last: bool },
        /// How much of what arrived the page has read since it last said so.
        taken: struct { id: Id, bytes: u64 },
        release: Id,
    };

    pub const Open = struct {
        id: Id,
        url: []const u8,
        headers: []const Request.Header,
        user_agent: []const u8,
        reach: Request.Reach,
        /// The host and port to which one connection may be CONNECTING at a time.
        gate: ?[]const u8,
        /// By what its cookies are found, and its answer's kept.
        cookies: ?cookies.SocketFacts,
        /// Somebody is shown the handshake.
        keeps_text: bool,
    };

    pub const News = union(enum) {
        /// The request went out: its text.
        request: struct { id: Id, text: []const u8 },
        answer: struct {
            id: Id,
            status: u16,
            version: @FieldType(platform.HttpResponseHead, "version"),
            headers: []const Request.Header,
            verified: bool,
            text: []const u8,
            outcome: platform.TransferOutcome,
        },
        chunk: struct { id: Id, kind: platform.WebSocketFrameKind, bytes: []const u8, bytes_left: u64, more_fragments: bool },
        /// So much more may be sent.
        took: struct { id: Id, bytes: u64 },
        /// The connection has ended: lost, or what came was no WebSocket's.
        over: struct { id: Id, lost: bool },

        pub fn id(self: *const News) Id {
            return switch (self.*) {
                inline else => |its| its.id,
            };
        }
    };
};

/// Whether `text` is an HTTP token (RFC 9110 5.6.2).
pub fn isToken(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |byte| switch (byte) {
        '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~', '0'...'9', 'A'...'Z', 'a'...'z' => {},
        else => return false,
    };
    return true;
}

/// `NetworkRequest`, as far as a page's process says it. What is not here the
/// browser's process has its own values for: how long a connection may take, that
/// curl follows no redirect (Fetch does), what it writes to a log.
pub const Request = struct {
    url: []const u8,
    method: []const u8,
    headers: []const Header,
    body: ?[]const u8,
    connection_key: ConnectionKey,
    priority: ?backend.StreamPriority,
    navigation: bool,
    urgent_start: bool,
    keepalive: bool,
    force_new_connection: bool,
    require_http2: bool,
    reach: Reach,
    emulated_latency_ms: u32,
    max_recv_speed_bps: u64,
    max_send_speed_bps: u64,
    /// By what its cookies are found, and its response's kept, in the browser's
    /// process: the header `Cookie` in `headers` is where they go.
    cookies: ?cookies.Facts,
    /// That header is a DevTools client's own.
    cookie_given: bool,
    offline: bool,
    nobodys: bool,
    /// The HTTP cache is the browser's process's too (relay_cache.zig).
    cache: ?NetworkRequest.CacheAsk,
    password_ask: ?NetworkRequest.PasswordAsk,
    proxy_password_for: u32,
    preflight: ?NetworkRequest.PreflightAsk,
    watched: ?NetworkRequest.Watched,
    tells_details: bool,
    instead_of: Id,

    /// What the browser's process has its own values for, or hears of by itself.
    const not_said = [_][]const u8{ "http_version", "connect_timeout_ms", "tls_handshake_timeout_ms", "timeout_ms", "follow_redirects", "max_redirects", "verbose", "owned_values", "early" };

    // A field that `NetworkRequest` gets has to cross as well.
    comptime {
        fields: for (@typeInfo(NetworkRequest).@"struct".field_names) |name| {
            for (not_said) |other| if (std.mem.eql(u8, name, other)) continue :fields;
            if (!@hasField(Request, name)) @compileError("NetworkRequest." ++ name ++ " does not cross to the browser's process: messages.Request has no such field");
        }
    }

    pub const Header = NetworkRequest.Header;
    pub const ConnectionKey = struct { partition: ?[]const u8, credentials: bool };
    /// `address_space.Reach`, whose bits no message may choose.
    pub const Reach = struct { local: bool, loopback: bool, named: Named };
    const Named = @FieldType(@import("address_space.zig").Reach, "named");

    pub fn of(request: *const NetworkRequest) Request {
        return .{
            .url = request.url,
            .method = request.method,
            .headers = request.headers,
            .body = request.body,
            .connection_key = .{ .partition = request.connection_key.partition, .credentials = request.connection_key.credentials },
            .priority = request.priority,
            .navigation = request.navigation,
            .urgent_start = request.urgent_start,
            .keepalive = request.keepalive,
            .force_new_connection = request.force_new_connection,
            .require_http2 = request.require_http2,
            .reach = .{ .local = request.reach.local, .loopback = request.reach.loopback, .named = request.reach.named },
            .emulated_latency_ms = request.emulated_latency_ms,
            .max_recv_speed_bps = request.max_recv_speed_bps,
            .max_send_speed_bps = request.max_send_speed_bps,
            .cookies = request.cookies,
            .cookie_given = request.cookie_given,
            .offline = request.offline,
            .nobodys = request.nobodys,
            .cache = request.cache,
            .password_ask = request.password_ask,
            .proxy_password_for = request.proxy_password_for,
            .preflight = request.preflight,
            .watched = request.watched,
            .tells_details = request.tells_details,
            .instead_of = request.instead_of,
        };
    }

    /// BORROWED from `self`.
    pub fn asked(self: *const Request) NetworkRequest {
        return .{
            .url = self.url,
            .method = self.method,
            .headers = self.headers,
            .body = self.body,
            .http_version = .http_2,
            .connection_key = .{ .partition = self.connection_key.partition, .credentials = self.connection_key.credentials },
            .priority = self.priority,
            .navigation = self.navigation,
            .urgent_start = self.urgent_start,
            .keepalive = self.keepalive,
            .force_new_connection = self.force_new_connection,
            .require_http2 = self.require_http2,
            .reach = .{ .local = self.reach.local, .loopback = self.reach.loopback, .named = self.reach.named },
            .emulated_latency_ms = self.emulated_latency_ms,
            .max_recv_speed_bps = self.max_recv_speed_bps,
            .max_send_speed_bps = self.max_send_speed_bps,
            .cookies = self.cookies,
            .cookie_given = self.cookie_given,
            .offline = self.offline,
            .nobodys = self.nobodys,
            .cache = self.cache,
            .password_ask = self.password_ask,
            .proxy_password_for = self.proxy_password_for,
            .preflight = self.preflight,
            .watched = self.watched,
            .tells_details = self.tells_details,
            .instead_of = self.instead_of,
        };
    }
};

/// A response without its body: every field of `NetworkResponse` that says
/// something of it, by the same name.
pub const Head = struct {
    status: u16,
    status_message: []const u8,
    http_version: backend.HttpVersion,
    headers: []const NetworkResponse.Header,
    encoded_body_size: ?u64,
    final_url: ?[]const u8,
    total_time_ms: u64,
    time_to_first_byte_ms: f64,
    first_interim_response_us: u32,
    redirect_count: u16,
    remote_ip: ?[]const u8,
    remote_port: ?u16,
    address_space: ?@import("address_space.zig").AddressSpace,
    cache_state: @FieldType(NetworkResponse, "cache_state"),
    held_store: Id,
    untold: Id,
    asked_by_proxy: u32,
    dns_lookup_time_ms: f64,
    connect_time_ms: f64,
    app_connect_time_ms: f64,
    pretransfer_time_ms: f64,
    redirect_time_ms: u64,
    connection_reused: bool,
    connection_id: i32,
    head_size: u32,
    certificate: ?backend.Certificate,
    queue_wait_ms: f64,

    // A field that `NetworkResponse` gets has to cross as well. (`is_clients`: what crosses is
    // the network's. `head_text` has the cookies in it that come, which are the browser's: its
    // process tells the client of it.)
    comptime {
        for (@typeInfo(NetworkResponse).@"struct".field_names) |name| {
            if (std.mem.eql(u8, name, "allocator") or std.mem.eql(u8, name, "body") or std.mem.eql(u8, name, "is_clients") or std.mem.eql(u8, name, "head_text")) continue;
            if (!@hasField(Head, name)) @compileError("NetworkResponse." ++ name ++ " does not cross to the page's process: messages.Head has no such field");
        }
    }

    /// BORROWED from `response`.
    pub fn of(response: *const NetworkResponse) Head {
        var head: Head = undefined;
        inline for (@typeInfo(Head).@"struct".field_names) |name| @field(head, name) = @field(response, name);
        return head;
    }

    /// OWNED, as a response is.
    pub fn toResponse(self: *const Head, allocator: Allocator) Allocator.Error!NetworkResponse {
        var response: NetworkResponse = undefined;
        response.is_clients = false;
        response.head_text = "";
        inline for (@typeInfo(Head).@"struct".field_names) |name| @field(response, name) = if (comptime std.mem.eql(u8, name, "headers")) &.{} else @field(self, name);
        response.allocator = allocator;
        response.body = null;
        // From here on `response` has what is its own, and nothing else.
        response.status_message = "";
        response.final_url = null;
        response.remote_ip = null;
        response.certificate = null;
        errdefer response.deinit();
        if (self.status_message.len > 0) response.status_message = try allocator.dupe(u8, self.status_message);
        if (self.final_url) |url| response.final_url = try allocator.dupe(u8, url);
        if (self.remote_ip) |ip| response.remote_ip = try allocator.dupe(u8, ip);
        if (self.certificate) |*certificate| response.certificate = try certificate.clone(allocator);
        const headers = try allocator.alloc(NetworkResponse.Header, self.headers.len);
        var made: usize = 0;
        errdefer {
            for (headers[0..made]) |header| {
                allocator.free(header.name);
                allocator.free(header.value);
            }
            allocator.free(headers);
        }
        for (self.headers, headers) |header, *to| {
            const name = try allocator.dupe(u8, header.name);
            errdefer allocator.free(name);
            to.* = .{ .name = name, .value = try allocator.dupe(u8, header.value) };
            made += 1;
        }
        response.headers = headers;
        return response;
    }
};

const testing = std.testing;

test "a response's head crosses whole, and nothing of it is lost when memory ends" {
    var headers = [_]NetworkResponse.Header{ .{ .name = "content-type", .value = "text/html" }, .{ .name = "x", .value = "" } };
    const response: NetworkResponse = .{
        .allocator = testing.allocator,
        .status = 203,
        .status_message = "Fine",
        .http_version = .http_2,
        .headers = &headers,
        .body = null,
        .final_url = "https://a.test/",
        .total_time_ms = 5,
        .time_to_first_byte_ms = 1.5,
        .redirect_count = 0,
        .remote_ip = "127.0.0.1",
        .remote_port = 443,
        .address_space = .loopback,
        .cache_state = .validated,
        .held_store = 7,
        .untold = 9,
        .asked_by_proxy = 2,
        .connection_reused = true,
        .connection_id = 12,
        .head_size = 300,
        .certificate = .{ .protocol = "TLS 1.3", .group = "X25519", .cipher = "AES_128_GCM", .subject = "a.test", .issuer = "An issuer", .names = &.{ "a.test", "*.a.test" }, .valid_from = 1, .valid_to = 2, .signature_algorithm = 0x804 },
        .queue_wait_ms = 0.25,
    };
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn cross(allocator: Allocator, from: *const NetworkResponse) !void {
            const head: Head = .of(from);
            var made = try head.toResponse(allocator);
            defer made.deinit();
            try testing.expectEqualDeep(head, Head.of(&made));
        }
    }.cross, .{&response});
}

test "what a request says is what the browser's process hears" {
    const request: NetworkRequest = .{
        .url = "https://a.test/x",
        .method = "PATCH",
        .headers = &.{.{ .name = "a", .value = "b" }},
        .body = "body",
        .http_version = .http_2,
        .connection_key = .{ .partition = "https://a.test", .credentials = true },
        .priority = .{ .urgency = 1, .incremental = true },
        .navigation = true,
        .urgent_start = true,
        .keepalive = true,
        .force_new_connection = true,
        .require_http2 = true,
        .reach = .{ .local = false, .loopback = true, .named = .local },
        .emulated_latency_ms = 3,
        .max_recv_speed_bps = 4,
        .max_send_speed_bps = 5,
        .cookies = .{ .is_top_level_navigation = true, .client_has_cross_site_ancestor = false, .has_storage_access = false, .initiator = "https://b.test", .url_list = &.{ "https://b.test/", "https://a.test/x" }, .dropped_cross_site = true, .method = "PATCH", .top_level_site = null },
        .cookie_given = true,
        .offline = true,
        .nobodys = true,
        .cache = .{ .partition = "https://a.test", .mode = .no_cache, .credentialed = true, .may_wait = true, .hold = true },
        .password_ask = .{ .partition = "https://a.test", .realm = "r" },
        .proxy_password_for = 3,
        .preflight = .{ .partition = "https://a.test", .origin = "https://b.test", .method = "PUT", .headers = &.{.{ .name = "x", .value = "y" }}, .goes_out = true, .includes_credentials = true, .is_always_needed = true },
        .watched = .{ .request = 1, .tab = 2, .worker = 3 },
        .tells_details = true,
        .instead_of = 6,
    };
    const said: Request = .of(&request);
    try testing.expectEqualDeep(request, said.asked());
}
