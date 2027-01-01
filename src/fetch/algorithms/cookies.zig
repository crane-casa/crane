//! Fetch's cookie infrastructure (§3.1): "append a request `Cookie`
//! header", which HTTP-network-or-cache fetch step 8.21.1 runs, and "parse
//! and store response `Set-Cookie` headers", which HTTP-network fetch step 16
//! runs - both only when includeCredentials is true.
//!
//! The cookie store is the user agent's one jar (src/cookiestore), which a
//! request carries from its client (`InternalRequest.cookie_jar`). A request
//! with no jar is one the user agent is "configured to disable cookies for":
//! it neither sends nor stores any.
//!
//! A page's process has no cookies: what decides which of them go with a request, and
//! which of its response's are kept, goes with the request to the browser's (`Facts`;
//! network/relay.zig, GitHub #691), which has the jar and does both. No
//! cookie that script may not see (HttpOnly) is ever in a page's process so.
//!
//! Spec: https://fetch.spec.whatwg.org/#cookie-header

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const HeaderList = @import("../internal/header_list.zig").HeaderList;

/// What the cookies of a request go by, beside its URL: plain data, as the request says
/// it. BORROWED from the request.
pub const Facts = struct {
    is_top_level_navigation: bool,
    client_has_cross_site_ancestor: bool,
    /// It is made by, or for, a document that has storage access, and has not left that one's origin (Storage Access API 3.1 "determine the initial storage-access eligibility", 3.4.2).
    has_storage_access: bool,
    /// The origin that a comparison of sites starts from (`sameSiteMode`).
    initiator: []const u8,
    /// Its URL list, the current one last; and whether another site's was in it
    /// before those.
    url_list: []const []const u8,
    dropped_cross_site: bool,
    method: []const u8,
    /// The site at the top that it is made below (its network partition key).
    top_level_site: ?[]const u8,

    pub fn of(request: *const InternalRequest) Facts {
        return .{
            .is_top_level_navigation = isTopLevelNavigation(request),
            .client_has_cross_site_ancestor = request.client_has_cross_site_ancestor,
            .has_storage_access = request.client_has_storage_access and staysInItsOrigin(request),
            .initiator = request.top_level_navigation_initiator_origin orelse switch (request.origin) {
                .origin => |origin| origin,
                // A user-agent request without a client starts at its own site.
                .client => request.getUrl(),
            },
            .url_list = request.url_list.items,
            .dropped_cross_site = request.dropped_urls_site == .cross_site,
            .method = request.method,
            .top_level_site = request.network_partition_key,
        };
    }

    pub fn currentUrl(self: *const Facts) []const u8 {
        return self.url_list[self.url_list.len - 1];
    }

    /// OWNED by `arena`.
    pub fn copy(self: *const Facts, arena: Allocator) Allocator.Error!Facts {
        var its = self.*;
        its.initiator = try arena.dupe(u8, self.initiator);
        its.method = try arena.dupe(u8, self.method);
        if (self.top_level_site) |site| its.top_level_site = try arena.dupe(u8, site);
        const list = try arena.alloc([]const u8, self.url_list.len);
        for (self.url_list, list) |url, *to| to.* = try arena.dupe(u8, url);
        its.url_list = list;
        return its;
    }

    /// (messages.zig: a page's process says it.)
    pub fn wireCheck(self: *const Facts) bool {
        return self.url_list.len != 0;
    }
};

/// The facts that go to the browser's process with `request`, where it has the network
/// and the jar: null in one process, and for a request that has no cookies.
pub fn factsFor(request: *const InternalRequest) ?Facts {
    const network = request.network orelse return null;
    if (network.channel == null or request.cookie_jar == null) return null;
    return .of(request);
}

/// Fetch "append a request `Cookie` header" for `request`: the value to
/// append, or null when there is nothing to send. OWNED.
pub fn requestCookieHeader(allocator: Allocator, request: *const InternalRequest) !?[]const u8 {
    return requestCookieHeaderTo(allocator, request, request.currentUrl());
}

/// `requestCookieHeader` for `request` as it is sent to `sent_url`: its current
/// URL, or the one that a client which held it gave.
pub fn requestCookieHeaderTo(allocator: Allocator, request: *const InternalRequest, sent_url: []const u8) !?[]const u8 {
    // 1. If the user agent is configured to disable cookies for request,
    //    then it should return.
    return headerOf(allocator, request.cookie_jar orelse return null, &.of(request), sent_url);
}

/// `requestCookieHeader`'s steps from 2 on, for a request of which `facts` are true, sent to
/// `sent_url`.
pub fn headerOf(allocator: Allocator, jar: *cookiestore.CookieJar, facts: *const Facts, sent_url: []const u8) !?[]const u8 {
    const url = RequestUrl.of(sent_url) orelse return null;
    if (!cookiestore.http_integration.hasCookiesForHost(jar, url.host)) return null;
    // 2. Let sameSite be the result of determining the same-site mode for
    //    request.
    const same_site = try sameSiteMode(allocator, facts);
    // 3. Let isSecure be true if request's current URL's scheme is "https" -
    //    deviation: true when the URL is potentially trustworthy, loopback
    //    http included, as all three browsers deem it (golden rule 2;
    //    whatwg/fetch#1827; RequestUrl.secure says why).
    // 4. Let httpOnlyAllowed be true.
    // 5. Let cookies be the result of running retrieve cookies given
    //    isSecure, request's current URL's host and path, httpOnlyAllowed,
    //    and sameSite.
    // Those of request's partition among them (CHIPS 2.5), where the host has any that is partitioned.
    var partition = if (cookiestore.http_integration.hasPartitionedCookiesForHost(jar, url.host)) try partitionBy(allocator, facts) else null;
    defer if (partition) |*own| own.deinit();
    // 6-7. If cookies is empty, return; otherwise serialize them.
    const value = try cookiestore.http_integration.generateCookieHeader(allocator, jar, .{
        .host = url.host,
        .path = url.path,
        .is_http = true,
        .is_secure = url.secure,
        .same_site = same_site,
        .partition_key = partition,
    });
    if (value.len == 0) {
        allocator.free(value);
        return null;
    }
    // 8. Append (`Cookie`, value) to request's header list - the caller's.
    return value;
}

/// Fetch "parse and store response `Set-Cookie` headers" given `request`
/// and a response whose header list is `headers`.
pub fn storeResponseCookies(allocator: Allocator, request: *const InternalRequest, headers: *const HeaderList) !void {
    // 1. If the user agent is configured to disable cookies for request,
    //    then it should return.
    const jar = request.cookie_jar orelse return;
    // No cookie to store: avoid a site/PSL comparison on ordinary responses.
    if (!headers.contains("Set-Cookie")) return;
    return storeFrom(allocator, jar, &.of(request), headers.iterator());
}

/// `storeResponseCookies`'s steps from 2 on, for the response to a request of which
/// `facts` are true; `headers` are its fields, each with a `name` and a `value`.
pub fn storeFrom(allocator: Allocator, jar: *cookiestore.CookieJar, facts: *const Facts, headers: anytype) !void {
    const url = RequestUrl.of(facts.currentUrl()) orelse return;
    // 2. allowNonHostOnlyCookieForPublicSuffix is false.
    // 3. isSecure: request's current URL's scheme is "https" - deviation:
    //    a potentially trustworthy URL, as in requestCookieHeader step 3.
    // 4. httpOnlyAllowed is true.
    // RFC 6265bis 5.7 step 18.3: a top-level navigation's response may
    // create every SameSite kind even when its request could not send it.
    // Chromium ComputeSameSiteContextForResponse does the same (Q6).
    const top_level = facts.is_top_level_navigation;
    // Where a cookie that says Partitioned goes (CHIPS 2.3): a comparison of sites, which few responses need.
    var partition: ?cookiestore.PartitionKey = null;
    defer if (partition) |*own| own.deinit();
    for (headers) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "Set-Cookie") or std.ascii.findIgnoreCase(header.value, "partitioned") == null) continue;
        partition = try partitionBy(allocator, facts);
        break;
    }
    if (partition == null and cookiestore.http_integration.goesByUser(jar)) partition = try partitionBy(allocator, facts);
    const options: cookiestore.StoreOptions = .{
        .is_secure = url.secure,
        .host = url.host,
        .http_only_allowed = true,
        .same_site_strict_or_lax_allowed = top_level or try sameSiteMode(allocator, facts) == .strict_or_less,
        .partition = partition,
        // The stored cookie's source scheme and port: the response's URL,
        // as Chromium's CanonicalCookie::Create records them.
        .source = url.source(.network),
    };
    // 6. For each header of response's header list whose name is
    //    `Set-Cookie` (each processed on its own - they never combine):
    //    6.2. parse and store a cookie given its value, isSecure, and
    //         request's current URL's host and path;
    //    6.3. garbage collect cookies for the host - the jar does, as it
    //         stores.
    for (headers) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "Set-Cookie")) continue;
        _ = try cookiestore.http_integration.parseAndStoreCookie(allocator, jar, header.value, url.path, options);
    }
}

/// The partition of `request`'s cookies: of the site at the top that it is made below (`network_partition_key`), and whether its client, or its
/// own URL, is of another. A page that is navigated to is at the top itself, whoever goes there. The key OWNS its site where it had to make one.
pub fn partitionBy(allocator: Allocator, facts: *const Facts) !?cookiestore.PartitionKey {
    const url = facts.currentUrl();
    if (!facts.is_top_level_navigation) {
        var partition = (try cookiestore.partitionOf(allocator, facts.top_level_site, url, facts.client_has_cross_site_ancestor)) orelse return null;
        partition.has_storage_access = facts.has_storage_access;
        return partition;
    }
    return .{ .top_level_site = (try cookiestore.siteOf(allocator, url)) orelse return null, .allocator = allocator };
}

/// Whether each URL of `request` is of the origin of the document that it is for: its client's, or a navigation's own first one (3.3 step 1.2 has compared that with the document that goes).
fn staysInItsOrigin(request: *const InternalRequest) bool {
    const urls = request.url_list.items;
    const own = if (request.mode == .navigate) urls[0] else switch (request.origin) {
        .origin => |origin| origin,
        .client => return false,
    };
    for (urls) |url| if (!isOfOrigin(own, url)) return false;
    return request.dropped_urls_site == .same_origin;
}

fn isOfOrigin(own: []const u8, url: []const u8) bool {
    const a = RequestUrl.of(own) orelse return false;
    const b = RequestUrl.of(url) orelse return false;
    return a.cryptographic == b.cryptographic and a.port == b.port and std.ascii.eqlIgnoreCase(a.host, b.host);
}

/// A top-level navigation request, for SameSite cookies: mode "navigate"
/// and destination "document" (Fetch "determine the same-site mode" step 3),
/// or a Request constructor's copy of one - a service worker's
/// fetch(event.request), destination "" (InternalRequest.main_frame_navigation:
/// Chrome, Firefox and Safari keep it top-level; whatwg/fetch#1327).
fn isTopLevelNavigation(request: *const InternalRequest) bool {
    return request.mode == .navigate and (request.destination == .document or request.main_frame_navigation);
}

/// Fetch "determine the same-site mode" for `request`: a browser-shaped
/// replacement for its six steps, not a literal transcription. The browsers
/// retain Strict on same-site top-level navigation and permit Lax on
/// cross-site safe top-level navigation (RFC 6265bis 5.8.3); Fetch steps 2-3
/// currently order those decisions differently and step 1 only admits
/// GET/POST.
/// Keep site and navigation separate, as Chromium does in
/// ComputeSameSiteContextForRequest:
/// https://github.com/chromium/chromium/blob/main/net/cookies/cookie_util.cc
fn sameSiteMode(allocator: Allocator, facts: *const Facts) !cookiestore.SameSiteMode {
    const top_level = facts.is_top_level_navigation;
    // Fetch step 4: "If request's client's has cross-site ancestor is true,
    // then return "unset-or-less"" - RFC 6265bis 5.2: such a client's "site
    // for cookies" (5.2.1) is an opaque origin, same-site with no URL, so its
    // request is cross-site even to its own site, its navigation of itself
    // included (GH #473; cookies/samesite/iframe.https.html "Cross-site
    // navigating to cross-site fetches are cross-site",
    // setcookie-navigation.https.html "Cross-site to cross-site iframe
    // navigation ..."). Captured from the client when the request was made
    // (InternalRequest.client_has_cross_site_ancestor), never read from a
    // live Window here. Crane's cross-site mode is "none": a cookie without
    // SameSite is Lax (the user's ruling, 2026-10-20). Chromium computes a
    // frame's SiteForCookies from the frame tree
    // (content/browser/renderer_host/render_frame_host_impl.cc
    // ComputeIsolationInfoInternal: a subresource's walk starts at its
    // frame, a subframe navigation's at the frame's parent, and any
    // cross-site frame on the way leaves it null), and a null one is
    // CROSS_SITE (net/cookies/cookie_util.cc ComputeSameSiteContext).
    //
    // A frame's navigation follows Chromium, not the step's text (golden
    // rule 2: the browsers differ from the text, no newer spec; [ruling
    // ss473-4]): the request's bit is the "has cross-site ancestor" of the
    // initiator's origin nested in the navigated frame's container
    // (HTMLIFrameElement crossSiteForCookies), so the navigated frame's
    // parents count, not the initiator's. The two agree for a frame that
    // navigates itself or that its parent navigates; for a frame another
    // frame navigates by name, Chrome 157 (lane ss473's probe, top A) sent
    // no Strict cookie when a sibling A frame navigated an A frame under a
    // B frame to A ("case=i-target-under-cross-site-B-initiator-same-site
    // cookie=None"), and sent it when an A frame under a B frame navigated
    // an A child of the top to A ("case=ii-initiator-under-cross-site-B-
    // target-same-site cookie='strict_a.test=1; lax_a.test=1'"). Firefox
    // and Safari block third-party cookies there; only Chrome answers.
    //
    // A top-level navigation keeps its own rules (step 3 and below): its site
    // for cookies is its URL's own - Chromium's main-frame navigation, which
    // ComputeSameSiteContext makes SAME_SITE_STRICT for a same-site initiator
    // whatever the initiator's ancestors.
    if (!top_level and facts.client_has_cross_site_ancestor) return .none;
    var sites = cookiestore.SiteComparison.init(allocator, facts.initiator);
    defer sites.deinit();
    var same_site = try sites.matches(facts.currentUrl());
    // Fetch same-site mode step 5 / request redirect-taint:
    // https://fetch.spec.whatwg.org/#concept-request-tainted-origin
    // Preserve the origin-based site guard across the URL list. Browser
    // WPT failures stop at different assertions (row 24 Q6: no majority
    // evidence for a redirect exception); do not infer unreported results.
    if (same_site) {
        // currentUrl is the last entry, already checked above.
        for (facts.url_list[0 .. facts.url_list.len - 1]) |url| {
            if (!try sites.matches(url)) {
                same_site = false;
                break;
            }
        }
        // The hops a copy no longer lists - a service worker's request,
        // whose URL list is its current hop (InternalRequest.dropped_urls_site,
        // as Fetch Metadata reads it; whatwg/fetch#1335): a cross-site one
        // makes it cross-site too, as the request itself is. Its
        // fetch(event.request) after a cross-site redirect sends no Strict
        // cookies (same-site-cookies.https.html's "... with passthrough /
        // navpreload and cross-site redirect").
        if (facts.dropped_cross_site) same_site = false;
    }
    if (same_site) return .strict_or_less;
    if (top_level) {
        // RFC 6265bis 5.8.3 step 3: safe top-level navigation permits Lax
        // and Default. 5.6.7.2 permits recent Default on unsafe navigation;
        // all three browsers send it on form-post-blank (Q6).
        const method = facts.method;
        if (std.mem.eql(u8, method, "GET") or std.mem.eql(u8, method, "HEAD") or
            std.mem.eql(u8, method, "OPTIONS") or std.mem.eql(u8, method, "TRACE")) return .lax_or_less;
        return .lax_allowing_unsafe;
    }
    // Q6 integrator ruling: SameSite conformance sends None cross-site.
    // Firefox/Safari third-party blocking is a separate Browser privacy
    // policy, not a different SameSite rule; add no policy state here.
    return .none;
}

/// What the cookies of a WebSocket's handshake go by, beside its URL: it is a request
/// whose credentials mode is "include" (WebSockets 2.2). BORROWED.
pub const SocketFacts = struct {
    /// Its client's origin, serialized.
    origin: ?[]const u8,
    /// Fetch "determine the same-site mode" step 4: a client with a cross-site
    /// ancestor makes the handshake cross-site.
    client_has_cross_site_ancestor: bool,
    /// Its client has storage access, which is for a socket of its own host.
    client_has_storage_access: bool = false,
    /// The site at the top of the client's.
    top_level_site: ?[]const u8,

    fn isSameSite(self: *const SocketFacts, allocator: Allocator, url: []const u8) !bool {
        return !self.client_has_cross_site_ancestor and try cookiestore.websocketSameSite(allocator, self.origin, url);
    }

    fn partition(self: *const SocketFacts, allocator: Allocator, url: []const u8) !?cookiestore.PartitionKey {
        var key = (try cookiestore.partitionOf(allocator, self.top_level_site, url, self.client_has_cross_site_ancestor)) orelse return null;
        // (Its port is another one often, and its scheme always: cookies go by the host.)
        key.has_storage_access = self.client_has_storage_access and isOwnHost(self.origin orelse "", url);
        return key;
    }

    fn isOwnHost(origin: []const u8, url: []const u8) bool {
        const own = RequestUrl.of(origin) orelse return false;
        return std.ascii.eqlIgnoreCase(own.host, (RequestUrl.of(url) orelse return false).host);
    }

    /// OWNED by `arena`.
    pub fn copy(self: *const SocketFacts, arena: Allocator) Allocator.Error!SocketFacts {
        var its = self.*;
        if (self.origin) |origin| its.origin = try arena.dupe(u8, origin);
        if (self.top_level_site) |site| its.top_level_site = try arena.dupe(u8, site);
        return its;
    }
};

/// Fetch "append a request `Cookie` header" for the handshake of the socket `socket_url`: the value, or
/// null when there is none to send. OWNED.
pub fn socketHeaderOf(allocator: Allocator, jar: *cookiestore.CookieJar, facts: *const SocketFacts, socket_url: []const u8) !?[]u8 {
    const url = RequestUrl.of(socket_url) orelse return null;
    if (!cookiestore.http_integration.hasCookiesForHost(jar, url.host)) return null;
    const same_site = try facts.isSameSite(allocator, socket_url);
    const value = try cookiestore.http_integration.generateCookieHeader(allocator, jar, .{
        .host = url.host,
        .path = url.path,
        .is_http = true,
        .is_secure = url.secure,
        // A handshake is a subresource, never a top-level navigation.
        // A cross-site handshake sends only SameSite=None cookies: a cookie
        // without SameSite is Lax (Lax-by-default, the user's ruling 2026-10-20).
        .same_site = if (same_site) .strict_or_less else .none,
        .partition_key = try facts.partition(allocator, socket_url),
    });
    if (value.len == 0) {
        allocator.free(value);
        return null;
    }
    return value;
}

/// The cookies of the answer to that handshake, which Fetch stores even when the handshake
/// fails. `value`: one `Set-Cookie`.
pub fn storeSocketCookie(allocator: Allocator, jar: *cookiestore.CookieJar, facts: *const SocketFacts, socket_url: []const u8, value: []const u8) !void {
    const url = RequestUrl.of(socket_url) orelse return;
    _ = try cookiestore.http_integration.parseAndStoreCookie(allocator, jar, value, url.path, .{
        .is_secure = url.secure,
        .host = url.host,
        .http_only_allowed = true,
        .same_site_strict_or_lax_allowed = try facts.isSameSite(allocator, socket_url),
        .partition = facts.partition(allocator, socket_url) catch null,
        // Its source scheme and port: the handshake's URL (ws, wss),
        // as Chromium's CanonicalCookie::Create records them.
        .source = url.source(.network),
    });
}

const RequestUrl = cookiestore.RequestUrl;

test "Set-Cookie on a response goes in the jar, and comes back as Cookie for that host alone" {
    const allocator = std.testing.allocator;
    var jar = cookiestore.CookieJar.init(allocator);
    defer jar.deinit();

    const request = try InternalRequest.init(allocator, "http://a.test/dir/page");
    defer request.deinit();
    request.cookie_jar = &jar;
    var headers = HeaderList.init(allocator);
    defer headers.deinit();
    try headers.append("Content-Type", "text/plain");
    try headers.append("Set-Cookie", "one=1; Path=/");
    try headers.append("set-cookie", "two=2; Path=/; HttpOnly");
    try storeResponseCookies(allocator, request, &headers);
    try std.testing.expectEqual(2, jar.count());

    const value = (try requestCookieHeader(allocator, request)).?;
    defer allocator.free(value);
    try std.testing.expectEqualStrings("one=1; two=2", value);

    // Host-only: another host - even a subdomain - gets nothing.
    const other = try InternalRequest.init(allocator, "http://sub.a.test/");
    defer other.deinit();
    other.cookie_jar = &jar;
    try std.testing.expect(try requestCookieHeader(allocator, other) == null);
}

test "a request without a jar neither sends nor stores cookies" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "http://a.test/");
    defer request.deinit();
    var headers = HeaderList.init(allocator);
    defer headers.deinit();
    try headers.append("Set-Cookie", "one=1");
    try storeResponseCookies(allocator, request, &headers);
    try std.testing.expect(try requestCookieHeader(allocator, request) == null);
}
