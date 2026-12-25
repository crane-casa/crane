//! Whose a request's headers are, for a client that watches the Browser's requests and holds them (network/observer.zig;
//! CDP's Network.requestWillBeSent, Fetch.requestPaused and the `headers` of Fetch.continueRequest; GitHub #1303, #1304).
//!
//! Some are the request's own: the page's, its element's, its navigation's. The rest the network adds to every request on
//! its way, below the place where a client holds one. A client is told the request's own, and of the network's those that
//! it asks for: the cookies, the referrer and the user agent. A list that it gives takes the place of what it was told;
//! what the network adds comes after that, and gives way to a header of the same name in the list. So a client that adds a
//! header to the ones it was told (Playwright's and Puppeteer's users do) changes nothing else of the request.
//!
//! The division is Chrome's, where the two sides are two processes (BSD-3; reproduced, not copied): the interceptor
//! replaces the ResourceRequest's headers whole and a Referer is its referrer (content/browser/devtools/
//! devtools_url_loader_interceptor.cc HeadersOverride::SaveAndOverride), and the network service adds Sec-Fetch-*
//! (services/network/sec_header_helpers.cc), then the referrer, Accept-Encoding, Accept-Language and the jar's cookies
//! (net/url_request/url_request_http_job.cc AddExtraHeaders, AddCookieHeaderAndStart) as it sends the request. What
//! Chrome 160 tells and sends of each kind of request: wpt-results/lanes/cmds1/evidence/playwright/toldheaders-chrome160.txt,
//! continuerules-chrome160.txt. WebKit replaces the list whole as well, and its network process adds the cookies
//! (InspectorNetworkAgent::interceptWithRequest). Firefox tells every header that will be sent, and sends those that it is
//! given alone (remote/webdriver-bidi/modules/root/network.sys.mjs continueRequest).

const std = @import("std");
const Allocator = std.mem.Allocator;
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const network = @import("../network/root.zig");
const Header = network.NetworkRequest.Header;
const http_fetch = @import("http_fetch.zig");
const main_fetch = @import("main_fetch.zig");
const eql = std.ascii.eqlIgnoreCase;

/// The names of the headers that the network adds, where the request's own list has none: HTTP-network-or-cache fetch
/// step 8's, but for `Origin`, the client hints and `Sec-Purpose`, which Chrome gives the request itself. And "fetch"
/// step 14's default Accept-Language.
const networks = std.StaticStringMapWithEql(void, std.static_string_map.eqlAsciiIgnoreCase).initComptime(.{
    .{"Accept-Encoding"},
    .{"Accept-Language"},
    .{"Authorization"},
    .{"Cache-Control"},
    .{"Connection"},
    .{"Content-Length"},
    .{"Cookie"},
    .{"Host"},
    .{"If-Modified-Since"},
    .{"If-None-Match"},
    .{"Pragma"},
    .{"Proxy-Authorization"},
    .{"Referer"},
    .{"Sec-Fetch-Dest"},
    .{"Sec-Fetch-Mode"},
    .{"Sec-Fetch-Site"},
    .{"Sec-Fetch-User"},
    .{"User-Agent"},
});

/// Whether `name` is a header that the network adds to `request`.
fn isNetworks(request: *const InternalRequest, name: []const u8) bool {
    if (!networks.has(name)) return false;
    if (request.accept_language_by_fetch and eql(name, "Accept-Language")) return true;
    return !request.header_list.contains(name);
}

/// Whether a client that holds `request` is told `name`, a header of what waits to go to the network.
pub fn isTold(request: *const InternalRequest, name: []const u8) bool {
    return !isNetworks(request, name) or eql(name, "Cookie") or eql(name, "Referer") or eql(name, "User-Agent");
}

/// The headers of `request` as its fetch begins, before any of it goes out: its own, its referrer, its user agent and its
/// client hints, which Blink's renderer has given it by then (InspectorNetworkAgent::WillSendRequest). Fetch's default
/// Accept and Accept-Language are not among them: what goes over the network is told as it goes (Observer.request_sent).
/// All in `arena`.
pub fn asItBegins(arena: Allocator, request: *const InternalRequest) ![]const Header {
    var list: std.ArrayListUnmanaged(Header) = .empty;
    const own = &request.header_list;
    for (own.entries.items) |header| {
        if (request.accept_by_fetch and eql(header.name, "Accept")) continue;
        if (request.accept_language_by_fetch and eql(header.name, "Accept-Language")) continue;
        try list.append(arena, .{ .name = header.name, .value = header.value });
    }
    // What main fetch adds first of all (step 5).
    if (main_fetch.isNavigationDestination(request.destination) and !own.contains("Upgrade-Insecure-Requests")) {
        try list.append(arena, .{ .name = "Upgrade-Insecure-Requests", .value = "1" });
    }
    const policy = main_fetch.referrerPolicyOf(request);
    if (!own.contains("Origin")) if (try originOf(arena, request, policy)) |origin| try list.append(arena, .{ .name = "Origin", .value = origin });
    if (request.referrer == .url) if (try main_fetch.determineRequestReferrer(arena, policy, request.referrer.url, request.currentUrl())) |referrer| {
        try list.append(arena, .{ .name = "Referer", .value = referrer });
    };
    if (request.initiator == .prefetch) try list.append(arena, .{ .name = "Sec-Purpose", .value = "prefetch" });
    if (!own.contains("User-Agent")) try list.append(arena, .{ .name = "User-Agent", .value = http_fetch.userAgentOf(request) });
    try http_fetch.appendClientHints(arena, request, &list, @import("fetch_metadata.zig").isPotentiallyTrustworthyUrl(request.currentUrl()));
    return list.items;
}

/// The origin that `request` has from its maker: a navigation's that posts (Chrome's browser process gives it one), and
/// that of an element's own CORS request to another origin (Blink's FetchParameters::SetCrossOriginAccessControl). A
/// fetch()'s and an XMLHttpRequest's is the network's to add.
fn originOf(arena: Allocator, request: *const InternalRequest, policy: @FieldType(InternalRequest, "referrer_policy")) !?[]const u8 {
    if (request.mode == .navigate) return http_fetch.requestOriginHeader(arena, request, policy);
    if (request.mode != .cors or request.destination == .empty or request.origin == .client) return null;
    if (try request.currentUrlIsSameOrigin()) return null;
    return try request.serializeOrigin(arena);
}

/// The headers of `request`, which waited to go out with `waiting`, once its client lets it go with `given`: those, and
/// what the network adds, in the order of Chrome's. `Sec-Fetch-Site`, by which a server tells who made the request, is
/// never the client's to say. Without the cookies, unless they are in `given`: those are the jar's as it goes
/// (FetchJob.overrideNetworkRequest). The names and values are BORROWED; the list is `allocator`'s.
///
/// A redirect that made a GET of the request took the type of its body as well. A client that gives back the headers of the
/// request before it (Playwright does so by itself, for Chrome keeps none of a client's across a redirect) does not mean
/// that type, unless it gives a body too (`has_body`). Chrome sends, of a client's headers, those that are not as the
/// request had them, and so not that type either.
pub fn continued(allocator: Allocator, request: *const InternalRequest, waiting: []const Header, given: []const Header, has_body: bool) Allocator.Error!std.ArrayListUnmanaged(Header) {
    var list: std.ArrayListUnmanaged(Header) = .empty;
    errdefer list.deinit(allocator);
    for (given) |header| {
        if (eql(header.name, "Sec-Fetch-Site") or !has_body and isLost(request, header)) continue;
        try set(allocator, &list, header);
    }
    const count = list.items.len;
    for (waiting) |header| {
        if (!isNetworks(request, header.name) or eql(header.name, "Cookie") or find(list.items[0..count], header.name) != null) continue;
        try list.append(allocator, header);
    }
    // One that the page had set itself goes with the page's headers.
    if (find(list.items, "User-Agent") == null) try list.append(allocator, .{ .name = "User-Agent", .value = http_fetch.userAgentOf(request) });
    try network.wire_order.order(allocator, Header, list.items, .{ .initiator = .client, .list_len = count });
    return list;
}

/// Whether a redirect has taken `header` from `request`, with this value.
fn isLost(request: *const InternalRequest, header: Header) bool {
    for (request.lost_body_headers) |lost| if (eql(lost.name, header.name) and std.mem.eql(u8, lost.value, header.value)) return true;
    return false;
}

fn find(list: []const Header, name: []const u8) ?usize {
    for (list, 0..) |header, i| if (eql(header.name, name)) return i;
    return null;
}

/// `header` in `list`: in the place of one of its name, or after the others.
pub fn set(allocator: Allocator, list: *std.ArrayListUnmanaged(Header), header: Header) Allocator.Error!void {
    if (find(list.items, header.name)) |i| list.items[i] = header else try list.append(allocator, header);
}

/// `list` without a header called `name`.
pub fn remove(list: *std.ArrayListUnmanaged(Header), name: []const u8) void {
    if (find(list.items, name)) |i| _ = list.orderedRemove(i);
}

fn expectNames(expected: []const []const u8, headers: []const Header) !void {
    errdefer for (headers) |header| std.debug.print("{s}: {s}\n", .{ header.name, header.value });
    try std.testing.expectEqual(expected.len, headers.len);
    for (expected, headers) |name, header| try std.testing.expectEqualStrings(name, header.name);
}

test "a client is told the request's own headers and who asks, and not what the network makes of it" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try request.header_list.append("x-own", "1");
    try request.header_list.append("Accept", "*/*");
    try request.header_list.append("Accept-Language", "en");
    request.accept_language_by_fetch = true;
    for ([_][]const u8{ "x-own", "accept", "Cookie", "referer", "User-Agent", "Origin", "sec-ch-ua", "Sec-Purpose" }) |name| try std.testing.expect(isTold(request, name));
    for ([_][]const u8{ "Accept-Language", "accept-encoding", "Connection", "Content-Length", "Sec-Fetch-Site", "Cache-Control", "If-None-Match", "Authorization" }) |name| {
        try std.testing.expect(!isTold(request, name));
    }
    // The page has set these itself.
    request.accept_language_by_fetch = false;
    try request.header_list.append("cache-control", "max-age=0");
    try request.header_list.append("Authorization", "mine");
    for ([_][]const u8{ "Accept-Language", "Cache-Control", "authorization" }) |name| try std.testing.expect(isTold(request, name));
}

test "a client's list takes the place of what it was told, and the network's headers come after it" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try request.header_list.append("x-own", "1");
    try request.header_list.append("Accept", "*/*");
    const waiting = [_]Header{
        .{ .name = "Connection", .value = "keep-alive" },
        .{ .name = "Content-Length", .value = "1" },
        .{ .name = "x-own", .value = "1" },
        .{ .name = "User-Agent", .value = "theirs" },
        .{ .name = "Accept", .value = "*/*" },
        .{ .name = "Origin", .value = "https://a.test" },
        .{ .name = "Sec-Fetch-Site", .value = "same-origin" },
        .{ .name = "Sec-Fetch-Mode", .value = "cors" },
        .{ .name = "Referer", .value = "https://a.test/" },
        .{ .name = "Accept-Encoding", .value = "gzip" },
        .{ .name = "Cookie", .value = "a=b" },
    };
    // Nothing of its own is left, and the cookies are asked for again.
    var none = try continued(allocator, request, &waiting, &.{}, false);
    defer none.deinit(allocator);
    try expectNames(&.{ "Connection", "Content-Length", "Sec-Fetch-Site", "Sec-Fetch-Mode", "Referer", "User-Agent", "Accept-Encoding" }, none.items);
    // The client's stand in its own order, its referrer where the network's was; one that is there twice is once.
    var some = try continued(allocator, request, &waiting, &.{
        .{ .name = "x-b", .value = "1" },
        .{ .name = "referer", .value = "https://b.test/" },
        .{ .name = "user-agent", .value = "mine" },
        .{ .name = "x-a", .value = "2" },
        .{ .name = "sec-fetch-site", .value = "none" },
        .{ .name = "X-B", .value = "3" },
        .{ .name = "Cookie", .value = "c=d" },
    }, false);
    defer some.deinit(allocator);
    try expectNames(&.{ "Connection", "Content-Length", "X-B", "user-agent", "x-a", "Cookie", "Sec-Fetch-Site", "Sec-Fetch-Mode", "referer", "Accept-Encoding" }, some.items);
    try std.testing.expectEqualStrings("3", some.items[2].value);
    try std.testing.expectEqualStrings("same-origin", some.items[6].value);
    try std.testing.expectEqualStrings("https://b.test/", some.items[8].value);
}

test "a header that a redirect has taken with the body comes back with another value, or with a body" {
    const allocator = std.testing.allocator;
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    for ([_][2][]const u8{ .{ "x-own", "1" }, .{ "Content-Type", "text/plain" }, .{ "Accept", "*/*" }, .{ "content-language", "en" } }) |header| try request.header_list.append(header[0], header[1]);
    try request.loseBodyHeaders();
    try std.testing.expectEqual(2, request.header_list.entries.items.len);
    const given = [_]Header{ .{ .name = "content-type", .value = "text/plain" }, .{ .name = "Content-Language", .value = "de" }, .{ .name = "x-own", .value = "1" } };
    var bare = try continued(allocator, request, &.{}, &given, false);
    defer bare.deinit(allocator);
    try expectNames(&.{ "Content-Language", "x-own", "User-Agent" }, bare.items);
    var full = try continued(allocator, request, &.{}, &given, true);
    defer full.deinit(allocator);
    try expectNames(&.{ "content-type", "Content-Language", "x-own", "User-Agent" }, full.items);
}
