//! Network Backend Trait - WHATWG Fetch Implementation
//!
//! This module defines the NetworkBackend interface that abstracts network
//! operations for the Fetch specification. Implementations can use libcurl,
//! native system APIs, or mock backends for testing.
//!
//! Spec: https://fetch.spec.whatwg.org/#http-network-fetch
//!
//! The backend handles:
//! - HTTP/1.1 and HTTP/2 connections
//! - TLS/SSL certificate validation
//! - Connection pooling and keep-alive
//! - Request/response streaming
//! - Proxy support
//! - Cookie handling (delegated to cookie store)

const std = @import("std");
const address_space = @import("address_space.zig");
const Allocator = std.mem.Allocator;

// =============================================================================
// Network Request/Response Types
// =============================================================================

/// HTTP version to use for requests.
pub const HttpVersion = enum {
    http_1_0,
    http_1_1,
    /// HTTP/2 where TLS negotiates it (ALPN), HTTP/1.1 otherwise - what
    /// browsers do: never an h2c upgrade on a cleartext connection.
    http_2,
    http_3,

    /// Return string representation for debugging.
    pub fn toString(self: HttpVersion) []const u8 {
        return switch (self) {
            .http_1_0 => "HTTP/1.0",
            .http_1_1 => "HTTP/1.1",
            .http_2 => "HTTP/2",
            .http_3 => "HTTP/3",
        };
    }
};

/// TLS version constraints.
pub const TlsVersion = enum {
    tls_1_0,
    tls_1_1,
    tls_1_2,
    tls_1_3,
};

/// Proxy configuration.
pub const ProxyConfig = struct {
    /// Proxy URL (e.g., "http://proxy.example.com:8080")
    url: []const u8,
    /// Username for proxy authentication (optional)
    username: ?[]const u8 = null,
    /// Password for proxy authentication (optional)
    password: ?[]const u8 = null,
    /// Bypass proxy for these hosts (comma-separated)
    no_proxy: ?[]const u8 = null,
};

/// Certificate verification options.
pub const CertVerifyOptions = struct {
    /// Verify the server's certificate chain
    verify_peer: bool = true,
    /// Verify the server's hostname matches certificate
    verify_host: bool = true,
    /// Path to CA certificate bundle (null = system default)
    ca_bundle_path: ?[]const u8 = null,
    /// The Browser's trust store - the system roots and `ca_bundle_path`,
    /// parsed once for the Browser (kit/curl trust.zig) - which its network
    /// context owns. BORROWED. Null: a request made outside a Browser, whose
    /// connection trusts one CA file (kit/curl options.zig).
    trust: ?*@import("kit_curl_share").trust.Store = null,
    /// Path to client certificate (for mutual TLS)
    client_cert_path: ?[]const u8 = null,
    /// Path to client private key (for mutual TLS)
    client_key_path: ?[]const u8 = null,
};

/// How long a connection may take to be made - the server's name, and the TCP
/// connects to all of its addresses together, the next of which begins before
/// the last has given up - before the request fails ([ruling sites2-36],
/// GitHub #2190; docs/deviations.md).
///
/// It is Crane's own. A host that drops what comes holds back the `load` event
/// of every page that asks it for a picture, and whoever waits for that. The
/// operating system gives up after 130 seconds on Linux and after 75 on a Mac,
/// having asked again after 1, 3, 7, 15 and 31 seconds: a host that has not
/// answered the first five does not answer. `load` of a page with one picture
/// at such an address came after 134 s in Chrome 160 and 30.5 s in Firefox 162
/// (Linux), and after 75 s in Safari 27.3 (macOS); with a frame there after
/// 134 s, 61 s and not within 200 s. Chrome leaves it to the system, under 4
/// minutes of its own (net/socket/transport_connect_job.cc TransportConnectJob::
/// ConnectionTimeout). Crane did the same from December 2026 on, when all three
/// did (GitHub #119, [ruling load119-1]).
///
/// What is connected has no limit but its TLS handshake's (below), however long
/// the server takes to answer.
pub const connect_cap_ms: u32 = 30 * std.time.ms_per_s;

/// How long a TLS handshake may take, from the moment the TCP connection is
/// made, before the request fails: Chrome's own cap on that part of the connect
/// alone (net/socket/ssl_connect_job.cc kSSLHandshakeTimeout, "Timeout for the
/// SSL handshake portion of the connect", 30 s; SSLConnectJob::DoSSLConnect
/// resets its timer to it; chromium/chromium main at f1f088ebe4, the file last
/// changed in 63ea5de2c8). Firefox's is the same: "Close a connection if tls
/// handshake does not finish in given number of seconds",
/// network.http.tls-handshake-timeout 30 (modules/libpref/init/all.js,
/// mozilla-firefox 3d5a8104be). Measured on one Mac
/// (wpt-results/lanes/load119/repro/reduce, a frame's pixel to a listener that
/// completes TCP and never reads the ClientHello): Chrome 158 30.6 s, Firefox
/// 161 30.6 s, Safari 27 no end within 126 s; Crane before 30.3 s, its 30 s cap
/// covering DNS, TCP and TLS together. Golden rule 2: Chrome and Firefox, the
/// majority, cap the handshake alone at 30 s. The curl backend times it from
/// the moment kit/curl sees the handshake begin (kit_curl.options.Handshakes);
/// a build whose kit cannot see that - a system libcurl, with no trust store of
/// the kit's (kit_curl.options.handshakes_observed false) - has no TLS cap:
/// its connect cap covers the handshake too (tests/fetch/load119_connect_caps_test.zig pins it).
pub const tls_handshake_cap_ms: u32 = 30 * std.time.ms_per_s;

/// RFC 9218's urgency (0 most urgent, 7 least) and incremental flag.
pub const StreamPriority = struct {
    urgency: u3 = 3,
    incremental: bool = false,
};

/// What a page says of a request: what is asked, of whom, how much it hurries
/// and what it may reach. Plain data, with nothing of the browser's in it: a
/// page's own process makes one and sends it (GitHub #691). By which way it
/// goes is the browser's to say (`Route`).
pub const NetworkRequest = struct {
    /// Request URL
    url: []const u8,
    /// HTTP method
    method: []const u8,
    /// Request headers as name-value pairs
    headers: []const Header,
    /// Request body (null for no body)
    body: ?[]const u8,
    /// HTTP version preference
    http_version: HttpVersion = .http_1_1,
    /// How long making the connection may take, in milliseconds
    /// (`connect_cap_ms`, unless a caller needs less).
    connect_timeout_ms: u32 = connect_cap_ms,
    /// How long a TLS handshake may take once the TCP connection is made, in
    /// milliseconds (`tls_handshake_cap_ms`); 0: no cap of its own.
    tls_handshake_timeout_ms: u32 = tls_handshake_cap_ms,
    /// Total request timeout in milliseconds (0 = no timeout)
    timeout_ms: u32 = 0,
    /// Follow redirects (for backends that support it)
    follow_redirects: bool = false,
    /// Maximum number of redirects to follow
    max_redirects: u32 = 20,
    /// What, with the URL's origin, identifies the connections the request
    /// may go out on (Fetch 2.6 "obtain a connection" steps 1.2-1.3): its
    /// network partition key and includeCredentials
    /// (network_context.ConnectionKey): the connection pool its transfer
    /// joins (Transfer.create) and the slot group it counts in
    /// (network_context.connectionGroupOf). The default: no key, no
    /// credentials - a request made outside Fetch.
    connection_key: @import("network_context.zig").ConnectionKey = .{},
    /// Enable verbose logging (for debugging)
    verbose: bool = false,
    /// Send this request only on an HTTP/2 connection, and on any other
    /// refuse it before a byte of it goes out: HTTP-network fetch step 8.3,
    /// for a body with a null source (made from a ReadableStream).
    require_http2: bool = false,
    /// The request's priority on the wire (its internal priority, Fetch
    /// "fetch" step 15): on HTTP/2, RFC 9218's `priority` field and the
    /// HEADERS frame's dependency and weight, as Chrome sends them; nothing
    /// on HTTP/1.1. Null: none (a request made outside Fetch).
    priority: ?StreamPriority = null,
    /// A navigation's request (Fetch request mode "navigate": the navigate
    /// algorithm's fetch): its news is handled at the agent's next task
    /// boundary rather than once a turn (Port.navigation_news; GH #220), as
    /// a browser handles a navigation's response the moment it arrives, in
    /// its browser process (Chromium's NavigationURLLoader).
    navigation: bool = false,
    /// A top-level navigation's request (mode "navigate", destination
    /// "document": a tab's or a popup's, each hop of its redirects; never a
    /// child navigable's): Firefox's urgent start (nsIClassOfService::
    /// UrgentStart, which nsDocShell's IsUrgentStart gives a top-level
    /// document load). Its transfer may open one of the spare connections
    /// past its destination's six and waits ahead of the destination's
    /// other transfers (network_context.SlotClass.urgent; GH #523).
    urgent_start: bool = false,
    /// Its client may go before it is answered (Fetch: its request's
    /// keepalive), and it goes on: a beacon, a ping, a report.
    keepalive: bool = false,
    /// HTTP-network fetch step 5's forceNewConnection: "obtain a connection"
    /// with new = "yes" - a new connection, never one from the pool - for
    /// HTTP-network-or-cache fetch step 17's retry of a 421 (Misdirected
    /// Request), which a reused (coalesced) connection answered.
    force_new_connection: bool = false,
    /// Not a request, but what one will need, made before anybody asks for it.
    early: Early = .no,
    /// The IP address spaces that the request may connect to (Local Network
    /// Access 3.1.1): there is no connection to an address in another, and one
    /// for whose server no other address is left ends as
    /// NetworkError.LocalNetworkAccess. So does one that would go out on a
    /// connection that is there already, to such an address.
    reach: address_space.Reach = .all,
    /// Emulated network conditions (CDP Network.emulateNetworkConditions*):
    /// minimum start latency in ms and download/upload throughput caps in
    /// bytes/second (0 = unthrottled).
    emulated_latency_ms: u32 = 0,
    max_recv_speed_bps: u64 = 0,
    max_send_speed_bps: u64 = 0,
    /// Header values the request owns, which `headers` points into - those
    /// fetch adds to the request it sends, such as the `Origin`
    /// HTTP-network-or-cache fetch appends. `http_fetch.freeNetworkRequest`
    /// frees each, and the list.
    owned_values: []const []const u8 = &.{},
    /// By what the browser's process adds the request's cookies, and keeps those of
    /// its response, where the page's has none (algorithms/cookies.zig `Facts`):
    /// the value of the header `Cookie` in `headers`, which says where it goes, is
    /// empty then, unless it is a client's (`cookie_given`). Null: in one process,
    /// where they are in `headers`; and for a request without cookies. BORROWED.
    cookies: ?@import("../algorithms/cookies.zig").Facts = null,
    /// Its `Cookie` header is a client's - that held it, or that gives one to
    /// every request of its page - and not the cookie jar's
    /// (FetchJob.overrideNetworkRequest).
    cookie_given: bool = false,
    /// Somebody hears of its answer, and with it of the server's certificate and the head
    /// as it came (`NetworkResponse.certificate`, `head_text`; Observer.hears_details).
    tells_details: bool = false,
    /// It is emulated to have no network (CDP): the HTTP cache of the browser's process
    /// may still answer it. In one process such a request is made where a client may
    /// hold it, and goes nowhere once it is let go (FetchJob.isOffLine).
    offline: bool = false,
    /// No page and no worker says that it is theirs, and the process that sends it to the
    /// browser's knows its own clients' rules alone: the browser's holds it to all that are in
    /// force (rules_in_force.zig). In one process that is done already.
    nobodys: bool = false,
    /// What the HTTP cache of the browser's process is asked for it, where the page's has
    /// none. Null: in one process, whose Fetch asks its own before there is any such
    /// request; and for one without a cache. BORROWED.
    cache: ?CacheAsk = null,
    /// Where the page's process has no passwords but those that it was given itself: what the
    /// browser's does with the header `Authorization` of `headers` (relay_passwords.zig).
    /// Null: nothing. BORROWED.
    password_ask: ?PasswordAsk = null,
    /// `Proxy-Authorization` in `headers` has the one that the page's process was given for
    /// the proxy that asked it so (`NetworkResponse.asked_by_proxy`): the browser's remembers
    /// it for that one, and sends it to no other. 0: the header, if there is one, is a client's.
    proxy_password_for: u32 = 0,
    /// It is a CORS preflight, and what one allows is remembered in the browser's process
    /// (relayed.zig). Null in one process. BORROWED.
    preflight: ?PreflightAsk = null,
    /// A DevTools session of the browser's process hears of it as it goes out and as its
    /// answer comes (NetworkRelay.Watcher). Null: none does; and in one process, where the
    /// fetch's observer hears that.
    watched: ?Watched = null,
    /// What the browser's process has of this request, which the page had put off, for the case
    /// that the page's goes first (NetworkChannel.putOff): it lets go of that as this comes. 0:
    /// nothing; and in one process.
    instead_of: u64 = 0,

    /// Whose it is, for whoever watches: numbers that nothing between here and there reads.
    pub const Watched = struct {
        request: u64,
        tab: u64,
        worker: u64,
        /// It goes again with the password that a client gave: whoever watches has heard of it
        /// as it went the first time (FetchJob.requestSentAgain), and hears its answer alone.
        is_again: bool = false,
    };

    pub const PasswordAsk = struct {
        /// The network partition key.
        partition: []const u8,
        /// The header has a password that this realm's challenge was answered with, which is
        /// to be remembered. Null: it is empty, and says where a remembered one goes.
        realm: ?[]const u8,
    };

    /// What CORS-preflight fetch reads of the request that it is for.
    pub const PreflightAsk = struct {
        /// The network partition key.
        partition: []const u8,
        /// Serialized.
        origin: []const u8,
        method: []const u8,
        headers: []const Header,
        includes_credentials: bool,
        /// The use-CORS-preflight flag.
        is_always_needed: bool,
        /// It goes out whatever is remembered: the page's process has asked for that already, and
        /// a client has heard of it since (Observer.hears_preflight).
        goes_out: bool = false,
    };

    /// What HTTP-network-or-cache fetch has decided of a request's use of the HTTP cache
    /// (relay_cache.zig; GitHub #691).
    pub const CacheAsk = struct {
        /// The network partition key.
        partition: []const u8,
        /// After its step 8.16.
        mode: @import("../internal/request.zig").CacheMode,
        /// includeCredentials.
        credentialed: bool,
        /// It may wait for a response of its key that is on its way.
        may_wait: bool,
        /// HTTP fetch may yet block its response, which is not stored before the page's
        /// process has said (`NetworkResponse.held_store`).
        hold: bool,
    };

    pub const Header = struct {
        name: []const u8,
        value: []const u8,
    };

    /// HTML's link types that name a site the page will go to soon (NetworkScheduler.startEarly).
    pub const Early = enum {
        no,
        /// "preconnect": the connection, which its pool keeps for a request to come.
        connection,
        /// "dns-prefetch": the address of the site's name.
        lookup,
    };

    /// Whether the request may be sent again whatever became of the first:
    /// its method is one of the safe ones that Fetch can send (RFC 9110
    /// 9.2.1, 9.2.2; TRACE is a forbidden method). Any other request goes out
    /// again only when the server cannot have applied it.
    pub fn isSafe(self: *const NetworkRequest) bool {
        return std.mem.eql(u8, self.method, "GET") or
            std.mem.eql(u8, self.method, "HEAD") or
            std.mem.eql(u8, self.method, "OPTIONS");
    }
};

/// What a connection's handshake chose, and what the server's certificate says of it.
pub const Certificate = @import("kit_curl_share").tls_session.Peer;

/// What the browser adds to a request (`NetworkRequest`), and a page neither
/// knows nor chooses: by which way it goes, what vouches for the server, and
/// whose connections it goes out on. A Browser's own requests have the one
/// that its network context names (`NetworkContext.routeFor`).
pub const Route = struct {
    /// The proxy. Null: what the system says.
    proxy: ?ProxyConfig = null,
    /// How the server's certificate is looked at, and by whose roots.
    cert_options: CertVerifyOptions = .{},
    /// Where its connection goes in place of the URL's host (host_rules.zig),
    /// unless a proxy makes it. BORROWED from the network context.
    connect_to: ?*const @import("kit_curl_share").options.ConnectTo = null,
    /// The network context of the Browser the request is made for: the
    /// connection share its transfer joins. Null: a transfer of its own (a
    /// unit test's). BORROWED: the Browser outlives its requests.
    network: ?*@import("network_context.zig").NetworkContext = null,
};

/// Network response from backend.
pub const NetworkResponse = struct {
    allocator: Allocator,

    /// HTTP status code
    status: u16,
    /// The status line's reason-phrase (Fetch's status message), owned; empty
    /// for none - HTTP/2 and later have none.
    status_message: []const u8 = "",
    /// HTTP version used
    http_version: HttpVersion,
    /// Response headers
    headers: []Header,
    /// Response body (may be null for HEAD requests or errors), its content
    /// codings undone (content_coding.zig: Fetch's "handle content codings").
    body: ?[]const u8,
    /// How many bytes of the body arrived, before its content codings were
    /// undone: the body info's encoded size (HTTP-network fetch
    /// 18.1.1.1.8). Null: as many as `body` has.
    encoded_body_size: ?u64 = null,
    /// Final URL after redirects (if different from request URL)
    final_url: ?[]const u8,
    /// Total time in milliseconds
    total_time_ms: u64,
    /// Time to first byte, in milliseconds after the transfer started, with
    /// its fraction (curl measures to the microsecond).
    time_to_first_byte_ms: f64,
    /// When the status line of the first 1xx interim response (100 Continue,
    /// 103 Early Hints) arrived, in microseconds after the transfer started;
    /// 0 when none came. `time_to_first_byte_ms` is then the final response's
    /// status line. A u32 of microseconds (71 minutes at most) fits the
    /// struct's padding: the response is no bigger for it, and a fetch-heavy
    /// page's memory does not move (lane maj4's cost window: a ?f64 here and
    /// 40 bytes more per curl transfer cost the fetch page ~1 MB).
    first_interim_response_us: u32 = 0,
    /// Number of redirects followed. (A u16: with it the small fields here
    /// fill their two words.)
    redirect_count: u16,
    /// Remote IP address
    remote_ip: ?[]const u8,
    /// Remote port
    remote_port: ?u16,
    /// The IP address space of the server's address. Null through a proxy:
    /// what is behind it only the proxy knows.
    address_space: ?address_space.AddressSpace = null,
    /// It is a stored response, or one that the server said is as it was stored: said by
    /// the browser's process, whose HTTP cache a page's asks (relay_cache.zig).
    cache_state: @import("../internal/response.zig").CacheState = .empty,
    /// The transfer whose response that process stores once it hears that HTTP fetch has
    /// let it through (NetworkChannel.decideStore). 0: none.
    held_store: u64 = 0,
    /// Whoever watches (`NetworkRequest.watched`) has not heard of this answer yet, which asks for a
    /// password: he does once the page's process says that nobody gives one
    /// (NetworkChannel.tellAnswer). 0: he has, or nobody watches.
    untold: u64 = 0,
    /// The proxy that asks for a password by it (a 407), as the browser's process calls it to
    /// a page's, which hears nothing else of one.
    asked_by_proxy: u32 = 0,
    /// A client that held the request answered it (observer.fulfilledResponse): the browser's
    /// process has not heard of it.
    is_clients: bool = false,

    // === Resource Timing API fields ===
    // All times are in milliseconds after the transfer started, with their
    // fractions: curl measures each phase to the microsecond, and a loopback
    // connection's phases all fall within one millisecond. Floored to whole
    // milliseconds, a fresh connection's TLS start fell on the transfer's
    // start, in fetchStart's coarsening tick (lane flaky6). Fetch records
    // each connection timing info time as the unsafe shared current time
    // ("record connection timing info") and coarsens it only when exposed
    // (HR-Time "coarsen time", 125 us in Crane); Chrome, Firefox and Safari
    // keep the phases below a millisecond the same way.

    /// Time when DNS lookup completed
    dns_lookup_time_ms: f64 = 0,
    /// Time when TCP connection completed
    connect_time_ms: f64 = 0,
    /// Time when TLS handshake completed (0 for non-HTTPS)
    app_connect_time_ms: f64 = 0,
    /// Time when the request was about to be sent
    pretransfer_time_ms: f64 = 0,
    /// Time spent in redirects (when following redirects)
    redirect_time_ms: u64 = 0,
    /// Whether connection was reused from pool
    connection_reused: bool = false,
    /// The number of its connection, from 0, among those of the network's thread; -1: none.
    connection_id: i32 = -1,
    /// How many bytes its head was, status line and all.
    head_size: u32 = 0,
    /// Its head byte for byte as it came, `head_size` of them, where the request
    /// `tells_details` and it came over HTTP/1: HTTP/2 and 3 send a head packed. OWNED.
    head_text: []const u8 = "",
    /// Who the server is, where the request `tells_details` and there is TLS. OWNED.
    certificate: ?Certificate = null,
    /// How long the transfer waited for a connection slot before it started
    /// (network_context.max_connections_per_host), in milliseconds: the
    /// times above are after the transfer started, and so after this wait.
    queue_wait_ms: f64 = 0,

    pub const Header = struct {
        name: []const u8,
        value: []const u8,
    };

    /// Free all allocated memory.
    pub fn deinit(self: *NetworkResponse) void {
        // Free headers
        for (self.headers) |header| {
            self.allocator.free(header.name);
            self.allocator.free(header.value);
        }
        self.allocator.free(self.headers);

        // Free body
        if (self.body) |body| {
            self.allocator.free(body);
        }

        if (self.status_message.len > 0) self.allocator.free(self.status_message);
        if (self.head_text.len > 0) self.allocator.free(self.head_text);

        // Free final URL
        if (self.final_url) |url| {
            self.allocator.free(url);
        }

        // Free remote IP
        if (self.remote_ip) |ip| {
            self.allocator.free(ip);
        }
        if (self.certificate) |*certificate| certificate.deinit(self.allocator);
    }
};

/// Network error types.
pub const NetworkError = error{
    /// The server's address is in an IP address space that the request may
    /// not reach (NetworkRequest.reach).
    LocalNetworkAccess,
    /// Failed to resolve hostname
    DnsResolutionFailed,
    /// Connection refused by server
    ConnectionRefused,
    /// The proxy was not reached: nobody listens there, or its name has no
    /// address (Chromium's ERR_PROXY_CONNECTION_FAILED).
    ProxyConnectionFailed,
    /// The SOCKS proxy is there and did not connect to the site: it refused,
    /// wanted a password, closed, or is no SOCKS proxy (Chromium's
    /// ERR_SOCKS_CONNECTION_FAILED).
    SocksConnectionFailed,
    /// Connection timed out
    ConnectionTimeout,
    /// Request timed out
    RequestTimeout,
    /// SSL/TLS handshake failed
    SslHandshakeFailed,
    /// SSL/TLS certificate verification failed
    SslCertificateError,
    /// Too many redirects
    TooManyRedirects,
    /// Invalid URL
    InvalidUrl,
    /// Request was aborted
    Aborted,
    /// Network is unreachable
    NetworkUnreachable,
    /// Host is unreachable
    HostUnreachable,
    /// Connection reset by peer
    ConnectionReset,
    /// The connection closed with no response at all (libcurl's
    /// CURLE_GOT_NOTHING; Chromium's ERR_EMPTY_RESPONSE). Retried, and
    /// failed over, exactly as ConnectionReset, which it was before.
    EmptyResponse,
    /// The proxy answered CONNECT and opened no tunnel to the https: site
    /// (Chromium's ERR_TUNNEL_CONNECTION_FAILED). Not sent again, and no
    /// other proxy is asked: this one answered.
    TunnelFailed,
    /// The connection closed before the body its Content-Length announced
    /// was in (libcurl's CURLE_PARTIAL_FILE; Chromium's
    /// ERR_CONTENT_LENGTH_MISMATCH).
    ContentLengthMismatch,
    /// A chunked body ended before its last chunk (CURLE_PARTIAL_FILE on a
    /// chunked response; Chromium's ERR_INCOMPLETE_CHUNKED_ENCODING).
    IncompleteChunkedEncoding,
    /// A chunked body whose framing does not parse (libcurl's chunk parser
    /// fails it with CURLE_RECV_ERROR; Chromium's
    /// ERR_INVALID_CHUNKED_ENCODING).
    InvalidChunkedEncoding,
    /// Protocol error
    ProtocolError,
    /// Out of memory
    OutOfMemory,
    /// The body is not what its content codings make, or names more of them
    /// than a decoder chain nests: "handle content codings" returned failure
    /// (HTTP-network fetch 18.1.1.1.11 terminates the fetch). Chromium's
    /// ERR_CONTENT_DECODING_FAILED and ERR_CONTENT_DECODING_INIT_FAILED.
    ContentDecodingFailed,
    /// Unknown/unspecified error
    Unknown,
};

// =============================================================================
// Network Backend Interface
// =============================================================================

/// NetworkBackend is a vtable-based interface for network operations.
///
/// Implementations:
/// - MockBackend: For testing fetch algorithms without network
/// - LibcurlBackend: Production backend using libcurl (planned)
///
/// ## VTable Pattern and Type Erasure
///
/// This struct uses `*anyopaque` for the `ptr` field intentionally. This is the
/// idiomatic Zig pattern for type-erased interfaces (like vtables). The pattern:
///
/// 1. Store type-erased pointer (`*anyopaque`) alongside vtable
/// 2. VTable functions receive the erased pointer and cast it back
/// 3. This enables runtime polymorphism without generics
///
/// This is NOT a code smell - it's the correct approach for interfaces that:
/// - Need runtime dispatch (different backends selected at runtime)
/// - Don't benefit from comptime generics
/// - Follow the standard Zig pattern (see std.mem.Allocator)
///
/// Usage:
/// ```zig
/// const backend = MockBackend.init(allocator);
/// defer backend.deinit();
///
/// const response = try backend.send(allocator, &request, &.{});
/// defer response.deinit();
/// ```
pub const NetworkBackend = struct {
    /// Opaque pointer to backend implementation.
    ///
    /// This uses `*anyopaque` intentionally for type erasure - this is the
    /// idiomatic Zig pattern for vtable-based polymorphism. The VTable
    /// functions cast this back to the concrete type.
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Send a network request and return the response.
        send: *const fn (ptr: *anyopaque, allocator: Allocator, request: *const NetworkRequest, route: *const Route) NetworkError!NetworkResponse,

        /// Abort an in-flight request (if supported).
        abort: *const fn (ptr: *anyopaque) void,

        /// Check if the backend supports streaming responses.
        supportsStreaming: *const fn (ptr: *anyopaque) bool,

        /// Get backend name for debugging.
        getName: *const fn (ptr: *anyopaque) []const u8,

        /// Clean up backend resources.
        deinit: *const fn (ptr: *anyopaque) void,
    };

    /// Send a network request.
    pub fn send(self: NetworkBackend, allocator: Allocator, request: *const NetworkRequest, route: *const Route) NetworkError!NetworkResponse {
        return self.vtable.send(self.ptr, allocator, request, route);
    }

    /// Abort an in-flight request.
    pub fn abort(self: NetworkBackend) void {
        self.vtable.abort(self.ptr);
    }

    /// Check if backend supports streaming.
    pub fn supportsStreaming(self: NetworkBackend) bool {
        return self.vtable.supportsStreaming(self.ptr);
    }

    /// Get backend name.
    pub fn getName(self: NetworkBackend) []const u8 {
        return self.vtable.getName(self.ptr);
    }

    /// Clean up backend.
    pub fn deinit(self: NetworkBackend) void {
        self.vtable.deinit(self.ptr);
    }
};

// =============================================================================
// Mock Backend (for testing)
// =============================================================================

/// MockBackend provides a configurable mock for testing fetch algorithms
/// without making actual network requests.
pub const MockBackend = struct {
    allocator: Allocator,
    /// Canned responses keyed by URL
    responses: std.StringHashMapUnmanaged(MockResponse),
    /// Default response for unmatched URLs
    default_response: ?MockResponse,
    /// Record of requests made
    request_history: std.ArrayListUnmanaged(RecordedRequest),
    /// Whether to simulate network delay
    simulate_delay: bool,
    /// Simulated delay in milliseconds
    delay_ms: u32,
    /// Force all requests to fail with this error
    force_error: ?NetworkError,
    /// Aborted flag
    aborted: bool,

    pub const MockResponse = struct {
        status: u16 = 200,
        headers: []const NetworkResponse.Header = &.{},
        body: ?[]const u8 = null,
        error_to_return: ?NetworkError = null,
    };

    pub const RecordedRequest = struct {
        url: []const u8,
        method: []const u8,
        headers: []const NetworkRequest.Header,
        body: ?[]const u8,
    };

    const Self = @This();

    /// Initialize a new mock backend.
    pub fn init(allocator: Allocator) *Self {
        const self = allocator.create(Self) catch @panic("OOM");
        self.* = .{
            .allocator = allocator,
            .responses = .{},
            .default_response = null,
            .request_history = .empty,
            .simulate_delay = false,
            .delay_ms = 0,
            .force_error = null,
            .aborted = false,
        };
        return self;
    }

    /// Clean up mock backend.
    pub fn deinit(self: *Self) void {
        // Free response keys
        var it = self.responses.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
        }
        self.responses.deinit(self.allocator);

        // Free request history
        for (self.request_history.items) |req| {
            self.allocator.free(req.url);
            self.allocator.free(req.method);
            for (req.headers) |h| {
                self.allocator.free(h.name);
                self.allocator.free(h.value);
            }
            self.allocator.free(req.headers);
            if (req.body) |b| self.allocator.free(b);
        }
        self.request_history.deinit(self.allocator);

        self.allocator.destroy(self);
    }

    /// Add a canned response for a URL.
    pub fn addResponse(self: *Self, url: []const u8, response: MockResponse) !void {
        const owned_url = try self.allocator.dupe(u8, url);
        try self.responses.put(self.allocator, owned_url, response);
    }

    /// Set the default response for unmatched URLs.
    pub fn setDefaultResponse(self: *Self, response: MockResponse) void {
        self.default_response = response;
    }

    /// Enable network delay simulation.
    pub fn setDelay(self: *Self, delay_ms: u32) void {
        self.simulate_delay = true;
        self.delay_ms = delay_ms;
    }

    /// Force all requests to fail with an error.
    pub fn setForceError(self: *Self, err: NetworkError) void {
        self.force_error = err;
    }

    /// Clear force error.
    pub fn clearForceError(self: *Self) void {
        self.force_error = null;
    }

    /// Get the request history.
    pub fn getRequestHistory(self: *const Self) []const RecordedRequest {
        return self.request_history.items;
    }

    /// Clear request history.
    pub fn clearHistory(self: *Self) void {
        for (self.request_history.items) |req| {
            self.allocator.free(req.url);
            self.allocator.free(req.method);
            for (req.headers) |h| {
                self.allocator.free(h.name);
                self.allocator.free(h.value);
            }
            self.allocator.free(req.headers);
            if (req.body) |b| self.allocator.free(b);
        }
        self.request_history.clearRetainingCapacity();
    }

    /// Get as NetworkBackend interface.
    pub fn backend(self: *Self) NetworkBackend {
        return .{
            .ptr = self,
            .vtable = &vtable,
        };
    }

    // VTable implementation
    const vtable = NetworkBackend.VTable{
        .send = sendImpl,
        .abort = abortImpl,
        .supportsStreaming = supportsStreamingImpl,
        .getName = getNameImpl,
        .deinit = deinitImpl,
    };

    fn sendImpl(ptr: *anyopaque, allocator: Allocator, request: *const NetworkRequest, _: *const Route) NetworkError!NetworkResponse {
        const self: *Self = @ptrCast(@alignCast(ptr));

        // Check if aborted
        if (self.aborted) {
            return NetworkError.Aborted;
        }

        // Check for forced error
        if (self.force_error) |err| {
            return err;
        }

        // Record the request
        const recorded = RecordedRequest{
            .url = self.allocator.dupe(u8, request.url) catch return NetworkError.OutOfMemory,
            .method = self.allocator.dupe(u8, request.method) catch return NetworkError.OutOfMemory,
            .headers = blk: {
                const hdrs = self.allocator.alloc(NetworkRequest.Header, request.headers.len) catch return NetworkError.OutOfMemory;
                for (request.headers, 0..) |h, i| {
                    hdrs[i] = .{
                        .name = self.allocator.dupe(u8, h.name) catch return NetworkError.OutOfMemory,
                        .value = self.allocator.dupe(u8, h.value) catch return NetworkError.OutOfMemory,
                    };
                }
                break :blk hdrs;
            },
            .body = if (request.body) |b| self.allocator.dupe(u8, b) catch return NetworkError.OutOfMemory else null,
        };
        self.request_history.append(self.allocator, recorded) catch return NetworkError.OutOfMemory;

        // Simulate delay (note: in tests, delay simulation is typically disabled
        // or we just record the intended delay rather than actually sleeping)
        _ = self.simulate_delay;
        _ = self.delay_ms;

        // Look up response
        const mock_response: MockResponse = self.responses.get(request.url) orelse self.default_response orelse MockResponse{
            .status = 404,
            .body = "Not Found",
        };

        // Check for error response
        if (mock_response.error_to_return) |err| {
            return err;
        }

        // Build response
        const headers = allocator.alloc(NetworkResponse.Header, mock_response.headers.len) catch return NetworkError.OutOfMemory;
        for (mock_response.headers, 0..) |h, i| {
            headers[i] = .{
                .name = allocator.dupe(u8, h.name) catch return NetworkError.OutOfMemory,
                .value = allocator.dupe(u8, h.value) catch return NetworkError.OutOfMemory,
            };
        }

        return NetworkResponse{
            .allocator = allocator,
            .status = mock_response.status,
            .http_version = .http_1_1,
            .headers = headers,
            .body = if (mock_response.body) |b| allocator.dupe(u8, b) catch return NetworkError.OutOfMemory else null,
            .final_url = null,
            .total_time_ms = if (self.simulate_delay) self.delay_ms else 0,
            .time_to_first_byte_ms = 0,
            .redirect_count = 0,
            .remote_ip = null,
            .remote_port = null,
        };
    }

    fn abortImpl(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.aborted = true;
    }

    fn supportsStreamingImpl(_: *anyopaque) bool {
        return false;
    }

    fn getNameImpl(_: *anyopaque) []const u8 {
        return "MockBackend";
    }

    fn deinitImpl(ptr: *anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(ptr));
        self.deinit();
    }
};

// =============================================================================
// Connection Timing Info
// =============================================================================

/// Connection timing information for Resource Timing API.
/// Spec: https://w3c.github.io/resource-timing/#dom-performanceresourcetiming-secureconnectionstart
pub const ConnectionTimingInfo = struct {
    /// Time when DNS lookup started (relative to fetch start)
    dns_start_ms: u64 = 0,
    /// Time when DNS lookup ended
    dns_end_ms: u64 = 0,
    /// Time when connection started
    connect_start_ms: u64 = 0,
    /// Time when connection ended (TCP handshake complete)
    connect_end_ms: u64 = 0,
    /// Time when TLS handshake started (0 if not TLS)
    secure_connection_start_ms: u64 = 0,
    /// Whether this connection was reused from pool
    connection_reused: bool = false,
    /// ALPN protocol negotiated (e.g., "h2", "http/1.1")
    alpn_negotiated_protocol: ?[]const u8 = null,
};

// =============================================================================
// Tests
// =============================================================================

test "MockBackend - basic request/response" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    // Add a canned response
    try mock.addResponse("https://example.com/api", .{
        .status = 200,
        .headers = &.{
            .{ .name = "Content-Type", .value = "application/json" },
        },
        .body = "{\"ok\": true}",
    });

    const backend_iface = mock.backend();

    // Make a request
    const request = NetworkRequest{
        .url = "https://example.com/api",
        .method = "GET",
        .headers = &.{},
        .body = null,
    };

    var response = try backend_iface.send(allocator, &request, &.{});
    defer response.deinit();

    try std.testing.expectEqual(@as(u16, 200), response.status);
    try std.testing.expectEqualStrings("{\"ok\": true}", response.body.?);
    try std.testing.expectEqual(@as(usize, 1), response.headers.len);
    try std.testing.expectEqualStrings("Content-Type", response.headers[0].name);
}

test "MockBackend - request history" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    mock.setDefaultResponse(.{ .status = 200 });

    const backend_iface = mock.backend();

    // Make requests
    const request1 = NetworkRequest{
        .url = "https://example.com/a",
        .method = "GET",
        .headers = &.{},
        .body = null,
    };
    var response1 = try backend_iface.send(allocator, &request1, &.{});
    defer response1.deinit();

    const request2 = NetworkRequest{
        .url = "https://example.com/b",
        .method = "POST",
        .headers = &.{.{ .name = "Content-Type", .value = "text/plain" }},
        .body = "hello",
    };
    var response2 = try backend_iface.send(allocator, &request2, &.{});
    defer response2.deinit();

    // Check history
    const history = mock.getRequestHistory();
    try std.testing.expectEqual(@as(usize, 2), history.len);
    try std.testing.expectEqualStrings("https://example.com/a", history[0].url);
    try std.testing.expectEqualStrings("GET", history[0].method);
    try std.testing.expectEqualStrings("https://example.com/b", history[1].url);
    try std.testing.expectEqualStrings("POST", history[1].method);
    try std.testing.expectEqualStrings("hello", history[1].body.?);
}

test "MockBackend - forced error" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    mock.setForceError(NetworkError.ConnectionRefused);

    const backend_iface = mock.backend();

    const request = NetworkRequest{
        .url = "https://example.com/api",
        .method = "GET",
        .headers = &.{},
        .body = null,
    };

    const result = backend_iface.send(allocator, &request, &.{});
    try std.testing.expectError(NetworkError.ConnectionRefused, result);
}

test "MockBackend - abort" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    mock.setDefaultResponse(.{ .status = 200 });

    const backend_iface = mock.backend();

    // Abort before request
    backend_iface.abort();

    const request = NetworkRequest{
        .url = "https://example.com/api",
        .method = "GET",
        .headers = &.{},
        .body = null,
    };

    const result = backend_iface.send(allocator, &request, &.{});
    try std.testing.expectError(NetworkError.Aborted, result);
}

test "MockBackend - default 404 response" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    const backend_iface = mock.backend();

    const request = NetworkRequest{
        .url = "https://example.com/nonexistent",
        .method = "GET",
        .headers = &.{},
        .body = null,
    };

    var response = try backend_iface.send(allocator, &request, &.{});
    defer response.deinit();

    try std.testing.expectEqual(@as(u16, 404), response.status);
}

test "MockBackend - backend name" {
    const allocator = std.testing.allocator;

    const mock = MockBackend.init(allocator);
    defer mock.deinit();

    const backend_iface = mock.backend();
    try std.testing.expectEqualStrings("MockBackend", backend_iface.getName());
}

test "NetworkResponse - deinit frees memory" {
    const allocator = std.testing.allocator;

    var headers = try allocator.alloc(NetworkResponse.Header, 1);
    headers[0] = .{
        .name = try allocator.dupe(u8, "X-Test"),
        .value = try allocator.dupe(u8, "value"),
    };

    var response = NetworkResponse{
        .allocator = allocator,
        .status = 200,
        .http_version = .http_1_1,
        .headers = headers,
        .body = try allocator.dupe(u8, "test body"),
        .final_url = try allocator.dupe(u8, "https://final.com"),
        .total_time_ms = 100,
        .time_to_first_byte_ms = 50,
        .redirect_count = 0,
        .remote_ip = try allocator.dupe(u8, "127.0.0.1"),
        .remote_port = 443,
    };

    response.deinit();
    // If no leak, test passes
}

test "HttpVersion - toString" {
    try std.testing.expectEqualStrings("HTTP/1.0", HttpVersion.http_1_0.toString());
    try std.testing.expectEqualStrings("HTTP/1.1", HttpVersion.http_1_1.toString());
    try std.testing.expectEqualStrings("HTTP/2", HttpVersion.http_2.toString());
    try std.testing.expectEqualStrings("HTTP/3", HttpVersion.http_3.toString());
}

test "what a page says of a request is plain data, and what the browser adds is not in it" {
    try std.testing.expect(comptime isPlain(NetworkRequest));
    try std.testing.expect(!comptime isPlain(Route));
}

/// Whether a value of `T` is numbers, names and bytes, however many: nothing
/// that means something in one process alone.
fn isPlain(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .bool, .int, .float, .@"enum" => true,
        .optional => |o| isPlain(o.child),
        .array => |a| isPlain(a.child),
        .pointer => |p| p.size == .slice and isPlain(p.child),
        .@"struct" => |s| for (s.field_types) |F| {
            if (!isPlain(F)) break false;
        } else true,
        else => false,
    };
}

test "CertVerifyOptions - the default trust store is the system one" {
    const options: CertVerifyOptions = .{};
    try std.testing.expectEqual(@as(?[]const u8, null), options.ca_bundle_path);
    try std.testing.expect(options.verify_peer);
    try std.testing.expect(options.verify_host);
}
