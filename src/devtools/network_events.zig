//! The Network domain's event builders (lane cdpworker1, F3c; GH #87):
//! what a request, its response head and its headers look like in
//! Network.requestWillBeSent, responseReceived and their ExtraInfo
//! events, built from fetch's records alone - no session, no Browser, no
//! thread. The page sessions' observer (fetch_observer.zig) and the worker
//! sessions' (worker_fetch_observer.zig) both build their events with them,
//! so a worker's request reads exactly as a page's does. Moved here from
//! fetch_observer.zig unchanged.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch");
const infra = @import("infra");
const platform = @import("platform");
const protocol = @import("protocol/root.zig");
const body_text = @import("body_text.zig");
const network_resources = @import("network_resources.zig");

const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const N = protocol.Network;

/// The connection that a response came over, and when each part of it was over (GitHub #1302). OWNED copies.
pub const Connection = struct {
    /// The server's IP address, or its proxy's.
    address: []u8 = &.{},
    port: ?u16 = null,
    /// 0: none. (Chrome's of a response from its cache.)
    id: i64 = 0,
    reused: bool = false,
    /// The bytes of the response's head.
    head_size: u32 = 0,
    certificate: ?fetch.network.Certificate = null,
    timing: N.ResourceTiming,

    /// Of the answer `response` to a request that went out at `sent` (`monotonicSeconds`).
    pub fn of(allocator: Allocator, response: *const fetch.network.NetworkResponse, sent: f64) Allocator.Error!Connection {
        // Its phases, in milliseconds from `sent`: the network has them from when it
        // took the request up. -1: a kept connection has none, as in Chrome.
        const waited = response.queue_wait_ms;
        const made = !response.connection_reused;
        const secure = made and response.app_connect_time_ms > 0;
        const dns_end = waited + response.dns_lookup_time_ms;
        const connected = waited + response.connect_time_ms;
        const first_byte = waited + response.time_to_first_byte_ms;
        var self: Connection = .{
            .port = response.remote_port,
            .id = @as(i64, response.connection_id) + 1,
            .reused = response.connection_reused,
            .head_size = response.head_size,
            .timing = .{
                .requestTime = sent,
                .proxyStart = -1,
                .proxyEnd = -1,
                .dnsStart = if (made) waited else -1,
                .dnsEnd = if (made) dns_end else -1,
                .connectStart = if (made) dns_end else -1,
                .connectEnd = if (made) @max(connected, if (secure) waited + response.app_connect_time_ms else 0) else -1,
                .sslStart = if (secure) connected else -1,
                .sslEnd = if (secure) waited + response.app_connect_time_ms else -1,
                .workerStart = -1,
                .workerReady = -1,
                .workerFetchStart = -1,
                .workerRespondWithSettled = -1,
                .sendStart = waited + response.pretransfer_time_ms,
                .sendEnd = waited + response.pretransfer_time_ms,
                .pushStart = 0,
                .pushEnd = 0,
                .receiveHeadersStart = first_byte,
                .receiveHeadersEnd = @max(first_byte, (monotonicSeconds() - sent) * std.time.ms_per_s),
            },
        };
        errdefer self.deinit(allocator);
        if (response.remote_ip) |ip| self.address = if (std.mem.indexOfScalar(u8, ip, ':') != null) try std.fmt.allocPrint(allocator, "[{s}]", .{ip}) else try allocator.dupe(u8, ip);
        if (response.certificate) |*certificate| self.certificate = try certificate.clone(allocator);
        return self;
    }

    pub fn deinit(self: *Connection, allocator: Allocator) void {
        allocator.free(self.address);
        if (self.certificate) |*certificate| certificate.deinit(allocator);
        self.* = undefined;
    }

    fn details(self: *const Connection) ?N.SecurityDetails {
        const certificate = self.certificate orelse return null;
        return .{
            .protocol = certificate.protocol,
            .keyExchange = certificate.key_exchange,
            .keyExchangeGroup = if (certificate.group.len != 0) certificate.group else null,
            .cipher = certificate.cipher,
            .mac = if (certificate.mac.len != 0) certificate.mac else null,
            .certificateId = 0,
            .subjectName = certificate.subject,
            .sanList = certificate.names,
            .issuer = certificate.issuer,
            .validFrom = @floatFromInt(certificate.valid_from),
            .validTo = @floatFromInt(certificate.valid_to),
            .signedCertificateTimestampList = &.{},
            .certificateTransparencyCompliance = .unknown,
            .serverSignatureAlgorithm = if (certificate.signature_algorithm != 0) certificate.signature_algorithm else null,
            .encryptedClientHello = certificate.encrypted_hello,
        };
    }
};

/// What the network has said of a request that is on its way, for the events that tell of its response.
pub const Answered = struct {
    /// When it was asked for, or the last hop of it that a redirect led to (`monotonicSeconds`).
    asked: f64 = 0,
    /// When it went out.
    sent: f64 = 0,
    connection: ?Connection = null,
    /// The bytes of the head, which count with the body's in the end.
    head_size: u32 = 0,
    /// The cache had the body: none of it came over the network now.
    has_kept_body: bool = false,

    /// The request, or the next hop of it, begins: nothing is known of its answer.
    pub fn begins(self: *Answered, allocator: Allocator) void {
        self.forget(allocator);
        self.asked = monotonicSeconds();
    }

    pub fn goes(self: *Answered, allocator: Allocator) void {
        const asked = self.asked;
        self.forget(allocator);
        self.asked = asked;
        self.sent = monotonicSeconds();
    }

    pub fn comes(self: *Answered, allocator: Allocator, response: *const fetch.network.NetworkResponse) void {
        if (self.connection) |*before| before.deinit(allocator);
        self.connection = Connection.of(allocator, response, if (self.sent != 0) self.sent else monotonicSeconds()) catch null;
        self.head_size = response.head_size;
    }

    /// The response `head` is this request's: it has the connection from here on, or, of one that the cache gave, its time.
    pub fn giveTo(self: *Answered, head: *Head) void {
        head.connection = self.connection;
        self.connection = null;
        // (What a service worker made it of is the worker's.)
        if (head.worker != null) return;
        self.has_kept_body = head.has_kept_body;
        if (head.cached and self.asked != 0) head.kept_timing = keptTiming(self.asked);
    }

    /// The bytes that came over the network for the response, whose body has `encoded_length` of them.
    pub fn total(self: *const Answered, encoded_length: u64) u64 {
        return if (self.has_kept_body) self.head_size else self.head_size + encoded_length;
    }

    pub fn forget(self: *Answered, allocator: Allocator) void {
        if (self.connection) |*connection| connection.deinit(allocator);
        self.* = .{};
    }
};

/// The times of a response that the cache gives now, for a request of `asked` (`monotonicSeconds`): it was looked for at once, and there
/// is no connection. Chrome 160 tells it with times too, and with a millisecond or less before the look (GitHub #1555).
fn keptTiming(asked: f64) N.ResourceTiming {
    const came = @max(0, (monotonicSeconds() - asked) * std.time.ms_per_s);
    return .{
        .requestTime = asked,
        .proxyStart = -1,
        .proxyEnd = -1,
        .dnsStart = -1,
        .dnsEnd = -1,
        .connectStart = -1,
        .connectEnd = -1,
        .sslStart = -1,
        .sslEnd = -1,
        .workerStart = -1,
        .workerReady = -1,
        .workerFetchStart = -1,
        .workerRespondWithSettled = -1,
        .sendStart = 0,
        .sendEnd = 0,
        .pushStart = 0,
        .pushEnd = 0,
        .receiveHeadersStart = came,
        .receiveHeadersEnd = came,
    };
}

/// A response's head, OWNED copies.
pub const Head = struct {
    url: []u8,
    status: u16,
    status_text: []u8,
    headers: std.json.ObjectMap,
    mime_type: []u8,
    charset: []u8,
    /// The HTTP version it came over; null for a response that did not.
    http_version: ?fetch.network.HttpVersion = null,
    /// What a service worker made it of; null where none answered.
    worker: ?InternalResponse.ServiceWorkerSource = null,
    /// The cache of the Cache API that it was found in. Empty: none.
    cache_name: []u8 = &.{},
    /// It came from the HTTP cache.
    cached: bool = false,
    /// Its body did, whether the head did too or the server was asked if that body is right still.
    has_kept_body: bool = false,
    /// Of one from the cache (`Answered.giveTo`).
    kept_timing: ?N.ResourceTiming = null,
    /// When it came, in milliseconds since 1970.
    received: f64 = 0,
    /// What it came over; null: no network, or nothing is known.
    connection: ?Connection = null,

    pub fn of(allocator: Allocator, response: *const InternalResponse) !Head {
        var headers: std.json.ObjectMap = .empty;
        errdefer freeHeaders(allocator, &headers);
        // The values of one name are one list, as script reads them (Blink's
        // HTTPHeaderMap); a cookie is no part of a list, and stands on a line of
        // its own.
        for (response.header_list.entries.items) |h| {
            try joinHeader(allocator, &headers, h.name, h.value, if (std.ascii.eqlIgnoreCase(h.name, "Set-Cookie")) "\n" else ", ");
        }
        sortHeaders(&headers);
        const url = try allocator.dupe(u8, if (response.url_list.items.len > 0) response.url_list.items[response.url_list.items.len - 1] else "");
        errdefer allocator.free(url);
        const status_text = try allocator.dupe(u8, response.status_message);
        errdefer allocator.free(status_text);
        const content_type = headerOf(&headers, "content-type");
        const mime = try allocator.dupe(u8, if (content_type) |v| essence(v) else "");
        errdefer allocator.free(mime);
        const charset = try allocator.dupe(u8, if (content_type) |v| charsetOf(v) else "");
        errdefer allocator.free(charset);
        const of_worker = response.service_worker_timing_info != null;
        const cache_name = try allocator.dupe(u8, if (of_worker) response.cache_name else "");
        return .{
            .url = url,
            .status = response.status,
            .status_text = status_text,
            .headers = headers,
            .mime_type = mime,
            .charset = charset,
            .http_version = response.http_version,
            .worker = if (of_worker) response.service_worker_source else null,
            .cache_name = cache_name,
            .cached = response.cache_state == .local,
            .has_kept_body = response.cache_state != .empty,
            .received = wallSeconds() * std.time.ms_per_s,
        };
    }

    /// Of the response that `request` is handed. One of a service worker's has the address that was asked for, whatever the worker
    /// made it of and `response.url` says, as in Chrome.
    pub fn answering(allocator: Allocator, request: *const InternalRequest, response: *const InternalResponse) !Head {
        var head = try of(allocator, response);
        errdefer head.deinit(allocator);
        if (head.worker != null) {
            const url = try allocator.dupe(u8, request.currentUrl());
            allocator.free(head.url);
            head.url = url;
        }
        return head;
    }

    pub fn deinit(self: *Head, allocator: Allocator) void {
        allocator.free(self.url);
        allocator.free(self.status_text);
        allocator.free(self.mime_type);
        allocator.free(self.charset);
        allocator.free(self.cache_name);
        freeHeaders(allocator, &self.headers);
        if (self.connection) |*connection| connection.deinit(allocator);
    }

    pub fn toResponse(self: *const Head) N.Response {
        const connection: ?*const Connection = if (self.connection) |*its| its else null;
        return .{
            .url = self.url,
            .status = self.status,
            .statusText = self.status_text,
            .headers = .{ .object = self.headers },
            .mimeType = self.mime_type,
            .charset = self.charset,
            .connectionReused = if (connection) |its| its.reused else false,
            .connectionId = if (connection) |its| @floatFromInt(its.id) else 0,
            .remoteIPAddress = if (connection) |its| (if (its.address.len != 0) its.address else null) else null,
            .remotePort = if (connection) |its| (if (its.port) |port| port else null) else null,
            .encodedDataLength = if (connection) |its| @floatFromInt(its.head_size) else 0,
            .timing = if (connection) |its| its.timing else self.kept_timing,
            .securityDetails = if (connection) |its| its.details() else null,
            .securityState = securityStateOf(self.url),
            .protocol = protocolOf(self.url, self.http_version),
            .fromServiceWorker = self.worker != null,
            .serviceWorkerResponseSource = if (self.worker) |source| switch (source) {
                .script => .@"fallback-code",
                .cache_storage => .@"cache-storage",
                .http_cache => .@"http-cache",
                .network => .network,
            } else null,
            .cacheStorageCacheName = if (self.cache_name.len != 0) self.cache_name else null,
            // (Chrome's was_fetched_via_cache: from the store of a cache, whichever.)
            .fromDiskCache = self.cached or self.worker == .cache_storage,
            .fromPrefetchCache = false,
            .responseTime = self.received,
        };
    }
};

/// Network.Response.protocol. A response that came over HTTP names the
/// version it came over - its ALPN protocol or its connection's version
/// (net::HttpConnectionInfoToString: "http/1.0", "http/1.1", "h2", "h3";
/// Chrome 157 says "http/1.0" for an HTTP/1.0 server, lane tpw's probe,
/// tmp/plans/tpw-evidence/netprobe-chrome157.txt). One that did not names
/// its URL's scheme: Blink's InspectorNetworkAgent (BuildObjectForResource
/// Response) takes response.CurrentRequestUrl().Protocol() when there is no
/// ALPN protocol and the response is not HTTP - Chrome 157 (CDP probe, lane
/// tpg): "data" for a data: document, script, image, fetch() and XHR,
/// "file" for a file: document and its subresources, "blob" for a blob:
/// fetch.
pub fn protocolOf(url: []const u8, http_version: ?fetch.network.HttpVersion) []const u8 {
    if (http_version) |version| return switch (version) {
        .http_1_0 => "http/1.0",
        .http_1_1 => "http/1.1",
        .http_2 => "h2",
        .http_3 => "h3",
    };
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return "http/1.1";
    const scheme = url[0..colon];
    // An HTTP(S) response with no version told (made here: the HTTP cache's,
    // a fulfilled one) keeps HTTP/1.1.
    if (std.ascii.eqlIgnoreCase(scheme, "http") or std.ascii.eqlIgnoreCase(scheme, "https")) return "http/1.1";
    return scheme;
}

/// Whether Blink would serve `request` as static data from its memory
/// cache: a data: URL of a resource its ResourceFetcher loads - a script, a
/// stylesheet, an image, a font - never a raw one (fetch(), XHR) or a
/// navigation. ResourceFetcher::ResourceForStaticData makes the resource
/// from the URL itself and the load reports probe::MarkResourceAsCached, so
/// DevTools hears Network.requestServedFromCache before responseReceived,
/// and loadingFinished's encodedDataLength is 0 (Chrome 157, CDP probe, lane
/// tpg: a data: script, stylesheet and image - parser-inserted or not - do;
/// fetch() and XHR of a data: URL, and a data: document, do not).
pub fn isStaticData(request: *const InternalRequest) bool {
    if (request.mode == .navigate) return false;
    if (!std.ascii.startsWithIgnoreCase(request.currentUrl(), "data:")) return false;
    return switch (request.destination) {
        .script, .style, .image, .font => true,
        else => false,
    };
}

pub fn freeHeaders(allocator: Allocator, headers: *std.json.ObjectMap) void {
    var it = headers.iterator();
    while (it.next()) |e| {
        allocator.free(e.key_ptr.*);
        allocator.free(e.value_ptr.string);
    }
    headers.deinit(allocator);
}

/// A header of a Network.Headers object, by name in any case.
pub fn headerOf(headers: *const std.json.ObjectMap, name: []const u8) ?[]const u8 {
    var it = headers.iterator();
    while (it.next()) |e| if (std.ascii.eqlIgnoreCase(e.key_ptr.*, name)) return e.value_ptr.string;
    return null;
}

/// A response's (and an ExtraInfo event's) Headers object in Chrome's
/// order: by name, byte by byte - Chrome builds them as a base::Value::Dict,
/// a flat_map sorted by key (content/browser/devtools/protocol/
/// network_handler.cc BuildResponseHeaders / GetRawHeaders; BSD-3 -
/// reproduced, not copied). requestWillBeSent's request headers keep their
/// order (Blink's HTTPHeaderMap, which no client can rely on either).
pub fn sortHeaders(headers: *std.json.ObjectMap) void {
    const ByName = struct {
        keys: []const []const u8,
        pub fn lessThan(ctx: @This(), a: usize, b: usize) bool {
            return std.mem.lessThan(u8, ctx.keys[a], ctx.keys[b]);
        }
    };
    headers.sort(ByName{ .keys = headers.keys() });
}

/// Headers as CDP's Network.Headers object: a name seen twice is joined
/// with "\n", as Chrome's HeadersToDictionary joins them.
pub fn putHeader(allocator: Allocator, headers: *std.json.ObjectMap, name: []const u8, value: []const u8) !void {
    return joinHeader(allocator, headers, name, value, "\n");
}

fn joinHeader(allocator: Allocator, headers: *std.json.ObjectMap, name: []const u8, value: []const u8, between: []const u8) !void {
    if (headers.getPtr(name)) |existing| {
        const joined = try std.mem.concat(allocator, u8, &.{ existing.string, between, value });
        allocator.free(existing.string);
        existing.* = .{ .string = joined };
        return;
    }
    const key = try allocator.dupe(u8, name);
    errdefer allocator.free(key);
    const copy = try allocator.dupe(u8, value);
    errdefer allocator.free(copy);
    try headers.put(allocator, key, .{ .string = copy });
}

/// `headersText` of the event that says a response's head as it came: each byte of it a
/// character, for a client takes the head's size from its length (Playwright's
/// `request.sizes()`). Null where the head did not come as text, or nobody kept it.
pub fn headersText(allocator: Allocator, response: *const fetch.network.NetworkResponse) !?[]const u8 {
    return if (response.head_text.len == 0) null else try infra.bytes.isomorphicDecodeToUtf8(allocator, response.head_text);
}

pub fn essence(content_type: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, content_type, ';') orelse content_type.len;
    return std.mem.trim(u8, content_type[0..end], " \t");
}

/// A Content-Type's charset parameter, unquoted ("" for none).
pub fn charsetOf(content_type: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, content_type, ';');
    _ = it.next();
    while (it.next()) |param| {
        const p = std.mem.trim(u8, param, " \t");
        const eq = std.mem.indexOfScalar(u8, p, '=') orelse continue;
        if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, p[0..eq], " \t"), "charset")) continue;
        return std.mem.trim(u8, p[eq + 1 ..], " \t\"");
    }
    return "";
}

pub fn securityStateOf(url: []const u8) protocol.Security.SecurityState {
    if (std.mem.startsWith(u8, url, "https:") or std.mem.startsWith(u8, url, "wss:")) return .secure;
    if (std.mem.startsWith(u8, url, "http:") or std.mem.startsWith(u8, url, "ws:")) return .insecure;
    return .neutral;
}

pub fn monotonicSeconds() f64 {
    return @as(f64, @floatFromInt(platform.monotonicNow().ns)) / std.time.ns_per_s;
}

pub fn wallSeconds() f64 {
    return @as(f64, @floatFromInt(platform.wallNow().ns_since_epoch)) / std.time.ns_per_s;
}

pub fn priorityOf(request: *const InternalRequest) N.ResourcePriority {
    return if (request.mode == .navigate or request.destination == .style) .VeryHigh else if (request.destination == .script) .High else .Low;
}

pub fn resourceTypeOf(request: *const InternalRequest) N.ResourceType {
    if (request.mode == .navigate) return .Document;
    // Chrome 157 reports both <link rel="icon"> and default /favicon.ico as
    // ResourceType "Other" (Blink RequestContextType::FAVICON -> InspectorPageAgent).
    if (request.is_favicon) return .Other;
    if (request.is_event_source) return .EventSource;
    if (request.initiator_type) |t| switch (t) {
        .xmlhttprequest => return .XHR,
        // fetch() of a data: URL is "Other" in Chrome 157, an XHR of one
        // "XHR" (lane tpw's CDP probe, tmp/plans/tpw-evidence/
        // netprobe-chrome157.txt: requestWillBeSent and responseReceived
        // both).
        .fetch => return if (isDataUrl(request)) .Other else .Fetch,
        .beacon, .ping => return .Ping,
        else => {},
    };
    return switch (request.destination) {
        .document, .iframe, .frame => .Document,
        .style => .Stylesheet,
        .image => .Image,
        .audio, .video => .Media,
        .font => .Font,
        .script, .worker, .sharedworker, .serviceworker, .audioworklet, .paintworklet => .Script,
        .track => .TextTrack,
        .manifest => .Manifest,
        .report => .CSPViolationReport,
        .empty => .Fetch,
        else => .Other,
    };
}

/// The type that `request` has in the Network events of its answer: a CORS
/// preflight's is "Preflight", which its requestWillBeSent does not say yet
/// (Chrome 160: preflight-chrome160.txt).
pub fn answeredTypeOf(request: *const InternalRequest) N.ResourceType {
    return if (request.preflight_of != null) .Preflight else resourceTypeOf(request);
}

/// Network.requestWillBeSent of the CORS preflight `request`, `request_id`, for
/// the request that the client knows as `for_id`: it is no frame's and no
/// document's, by which clients tell it from the page's own requests (Chrome:
/// content/browser/devtools/protocol/network_handler.cc NetworkHandler::
/// RequestSent, which the network service calls for it). In `arena`.
pub fn preflightWillBeSent(arena: Allocator, request: *const InternalRequest, request_id: []const u8, for_id: []const u8) !N.requestWillBeSent.Params {
    const n_request = try requestOf(arena, request, 0);
    return .{
        .requestId = request_id,
        .loaderId = "",
        .documentURL = n_request.url,
        .request = n_request,
        .timestamp = monotonicSeconds(),
        .wallTime = wallSeconds(),
        .initiator = .{ .type = .preflight, .url = n_request.url, .requestId = for_id },
        .redirectHasExtraInfo = false,
        .type = .Other,
        .hasUserGesture = false,
    };
}

pub fn isDataUrl(request: *const InternalRequest) bool {
    const url = request.getUrl();
    return url.len >= 5 and std.ascii.eqlIgnoreCase(url[0..5], "data:");
}

pub fn referrerPolicyOf(request: *const InternalRequest) @FieldType(N.Request, "referrerPolicy") {
    return switch (request.referrer_policy) {
        .no_referrer => .@"no-referrer",
        .no_referrer_when_downgrade => .@"no-referrer-when-downgrade",
        .same_origin => .@"same-origin",
        .origin => .origin,
        .strict_origin => .@"strict-origin",
        .origin_when_cross_origin => .@"origin-when-cross-origin",
        .unsafe_url => .@"unsafe-url",
        // The empty policy is the default: strict-origin-when-cross-origin.
        .empty, .strict_origin_when_cross_origin => .@"strict-origin-when-cross-origin",
    };
}

/// The bytes of the request's body, when they are here: a form's, an
/// XMLHttpRequest's, a fetch()'s. A stream's are still to come, and a file's to
/// be read.
pub fn postBytesOf(request: *const InternalRequest) ?[]const u8 {
    const body = request.body orelse return null;
    return switch (body) {
        .bytes => |bytes| bytes,
        .body => |b| if (b.pipe != null or b.lazy != null or b.source == .none) null else b.getBytes(),
    };
}

/// The Network.Request of `request` as its fetch begins, its strings in
/// `arena`: its headers are those that it has by then
/// (fetch/algorithms/told_headers.zig `asItBegins`).
pub fn requestOf(arena: Allocator, request: *const InternalRequest, max_post_data: u64) !N.Request {
    var headers: std.json.ObjectMap = .empty;
    for (try fetch.algorithms.told_headers.asItBegins(arena, request)) |h| try putHeader(arena, &headers, h.name, h.value);
    return describedWith(arena, request, headers, max_post_data);
}

/// The Network.Request of `request` while a client holds it, before
/// `waiting` goes to the network, and what a holder before this one changed
/// (chained sessions) is of the request that this one sees: its headers are
/// those that the client may change (told_headers.zig `isTold`), by name.
pub fn heldRequestOf(arena: Allocator, request: *const InternalRequest, waiting: *const fetch.network.NetworkRequest) !N.Request {
    var headers: std.json.ObjectMap = .empty;
    for (waiting.headers) |h| {
        if (!fetch.algorithms.told_headers.isTold(request, h.name)) continue;
        // In a page's process the place of the browser's cookies alone, which has no value there:
        // the browser's puts it into the event (paused_cookies.zig).
        if (waiting.cookies != null and !waiting.cookie_given and std.ascii.eqlIgnoreCase(h.name, "Cookie")) continue;
        try putHeader(arena, &headers, h.name, h.value);
    }
    sortHeaders(&headers);
    var result = try describedWith(arena, request, headers, network_resources.default_resource_buffer_size);
    const hash = std.mem.indexOfScalar(u8, waiting.url, '#');
    result.url = if (hash) |at| waiting.url[0..at] else waiting.url;
    result.method = waiting.method;
    return result;
}

/// The Network.Request of `request`, told with `headers`. Its post data as
/// Blink's BuildObjectForResourceRequest gives it: hasPostData for any body,
/// postData (UTF-8, Latin-1 fallback) and postDataEntries for a body of bytes
/// no longer than `max_post_data`.
fn describedWith(arena: Allocator, request: *const InternalRequest, headers: std.json.ObjectMap, max_post_data: u64) !N.Request {
    const url = request.currentUrl();
    const hash = std.mem.indexOfScalar(u8, url, '#');
    var result: N.Request = .{
        .url = if (hash) |at| url[0..at] else url,
        .urlFragment = if (hash) |at| url[at..] else null,
        .method = request.method,
        .headers = .{ .object = headers },
        .initialPriority = priorityOf(request),
        .referrerPolicy = referrerPolicyOf(request),
        .hasPostData = if (request.body != null) true else null,
    };
    if (postBytesOf(request)) |bytes| if (bytes.len <= max_post_data) {
        // An empty one is an entry of nothing, and no text.
        if (bytes.len > 0) result.postData = (try body_text.told(arena, bytes, .{ .mime_type = "text/plain" })).text;
        const entries = try arena.alloc(N.PostDataEntry, 1);
        entries[0] = .{ .bytes = try body_text.base64(arena, bytes) };
        result.postDataEntries = entries;
    };
    return result;
}

/// Network.eventSourceMessageReceived of `message`, on the request that the
/// client knows as `request_id`.
pub fn messageReceived(request_id: []const u8, message: *const fetch.network.observer.EventSourceMessage) N.eventSourceMessageReceived.Params {
    return .{ .requestId = request_id, .timestamp = monotonicSeconds(), .eventName = message.event_type, .eventId = message.last_event_id, .data = message.data };
}

/// A URL's host and port, as the Host header names them (RFC 9110 7.2).
pub fn hostOf(url: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return null;
    const rest = url[scheme_end + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    const authority = rest[0..end];
    const at = std.mem.lastIndexOfScalar(u8, authority, '@');
    const host = if (at) |i| authority[i + 1 ..] else authority;
    return if (host.len > 0) host else null;
}

/// The IP address space of the server that answered (NetworkResponse
/// .address_space), as the protocol names it: unknown behind a proxy.
pub fn addressSpaceOf(space: ?fetch.network.address_space.AddressSpace) N.IPAddressSpace {
    return switch (space orelse return .Unknown) {
        .loopback => .Loopback,
        .local => .Local,
        .public => .Public,
    };
}
