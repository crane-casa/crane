//! Partitioned cookies (CHIPS, specs/rfc/draft-cutler-httpbis-partitioned-cookies-01.md; GitHub #235): a cookie that says `Partitioned` is kept
//! for the site at the top that it was set below, and sent below that one alone. It was kept as any other cookie, and sent below each.
//!
//! The key has Chromium's ancestor bit too: whether the use is of another site than the one at the top, or has such a frame around it
//! (net/cookies/cookie_partition_key.h; WPT cookies/partitioned-cookies/partitioned-cookies-a-b-a-embed, which Chrome and Firefox pass).
const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const cookies = fetch.algorithms.cookies;
const Request = fetch.internal.InternalRequest;
const CookieJar = fetch.internal.CookieJar;

const allocator = testing.allocator;

/// Who asks for `url`: a page of the site `top` or a frame in it, or, for a navigation, somebody who goes there.
const Use = struct {
    top: ?[]const u8,
    url: []const u8,
    /// A frame of another site is around the one that asks, or it is of another site itself.
    below_another: bool = false,
    kind: enum { subresource, frame, page } = .subresource,

    fn request(self: Use, jar: *CookieJar) !*Request {
        const made = try Request.init(allocator, self.url);
        errdefer made.deinit();
        made.cookie_jar = jar;
        made.client_has_cross_site_ancestor = self.below_another;
        if (self.top) |site| made.network_partition_key = try made.allocator.dupe(u8, site);
        if (self.kind != .subresource) {
            made.mode = .navigate;
            made.destination = if (self.kind == .page) .document else .iframe;
        }
        return made;
    }

    fn set(self: Use, jar: *CookieJar, line: []const u8) !void {
        const made = try self.request(jar);
        defer made.deinit();
        var headers = fetch.HeaderList.init(allocator);
        defer headers.deinit();
        try headers.append("Set-Cookie", line);
        try cookies.storeResponseCookies(allocator, made, &headers);
    }

    fn expect(self: Use, jar: *CookieJar, want: []const u8) !void {
        const made = try self.request(jar);
        defer made.deinit();
        const sent = try cookies.requestCookieHeader(allocator, made);
        defer if (sent) |value| allocator.free(value);
        try testing.expectEqualStrings(want, sent orelse "");
    }
};

const a = "https://a.test";
const b = "https://b.test";
const c = "https://c.test";
/// A page of a asks b, and a frame of b in a page of a asks b.
const b_in_a: Use = .{ .top = a, .url = b ++ "/" };
const by_a_frame: Use = .{ .top = a, .url = b ++ "/x", .below_another = true };
const a_at_the_top: Use = .{ .top = a, .url = a ++ "/" };
const a_page: Use = .{ .top = a, .url = a ++ "/", .kind = .page };

test "a partitioned cookie is sent below the site that it was set below, and nowhere else (GitHub #235)" {
    var jar: CookieJar = .init(allocator);
    defer jar.deinit();
    try b_in_a.set(&jar, "p=1; Secure; SameSite=None; Partitioned");
    try testing.expectEqual(1, jar.count());
    try b_in_a.expect(&jar, "p=1");
    try by_a_frame.expect(&jar, "p=1");
    try (Use{ .top = a, .url = b ++ "/", .kind = .frame }).expect(&jar, "p=1");
    // Below another site, at the top itself, and where nobody says what is at the top.
    try (Use{ .top = c, .url = b ++ "/" }).expect(&jar, "");
    try (Use{ .top = b, .url = b ++ "/" }).expect(&jar, "");
    try (Use{ .top = b, .url = b ++ "/", .kind = .page }).expect(&jar, "");
    try (Use{ .top = null, .url = b ++ "/" }).expect(&jar, "");

    // One name in three places is three cookies, and each site ends its own.
    try (Use{ .top = c, .url = b ++ "/" }).set(&jar, "p=2; Secure; SameSite=None; PARTITIONED=what");
    try b_in_a.set(&jar, "p=3; Secure; SameSite=None");
    try testing.expectEqual(3, jar.count());
    try b_in_a.expect(&jar, "p=1; p=3");
    try (Use{ .top = c, .url = b ++ "/" }).expect(&jar, "p=2; p=3");
    try by_a_frame.set(&jar, "p=4; Secure; SameSite=None; partitioned");
    try b_in_a.expect(&jar, "p=4; p=3");
    try (Use{ .top = c, .url = b ++ "/" }).set(&jar, "p=; Max-Age=0; Secure; SameSite=None; Partitioned");
    try b_in_a.expect(&jar, "p=4; p=3");
    try b_in_a.set(&jar, "p=; Max-Age=0; Secure; SameSite=None; Partitioned");
    try b_in_a.expect(&jar, "p=3");
}

test "a site's own partition is not the one of its frame in somebody else's (GitHub #235)" {
    var jar: CookieJar = .init(allocator);
    defer jar.deinit();
    // By the page's own response, and by one of its site.
    try a_page.set(&jar, "own=1; Secure; SameSite=None; Partitioned");
    try a_at_the_top.set(&jar, "site=1; Secure; Domain=a.test; Partitioned");
    try a_at_the_top.expect(&jar, "own=1; site=1");
    try (Use{ .top = null, .url = a ++ "/", .kind = .page }).expect(&jar, "own=1; site=1");
    try (Use{ .top = a, .url = "https://www.a.test/", .kind = .frame }).expect(&jar, "site=1");
    // a in b in a, and a in c.
    try (Use{ .top = a, .url = a ++ "/", .below_another = true }).expect(&jar, "");
    try (Use{ .top = c, .url = a ++ "/" }).expect(&jar, "");
}

test "a partitioned cookie is Secure and below a site, or it is none (GitHub #235)" {
    var jar: CookieJar = .init(allocator);
    defer jar.deinit();
    try a_at_the_top.set(&jar, "p=1; Partitioned");
    try (Use{ .top = null, .url = a ++ "/" }).set(&jar, "p=1; Secure; Partitioned");
    try (Use{ .top = "null", .url = b ++ "/" }).set(&jar, "p=1; Secure; SameSite=None; Partitioned");
    try testing.expectEqual(0, jar.count());
    // Without the word all three are.
    try a_at_the_top.set(&jar, "p=1");
    try (Use{ .top = null, .url = a ++ "/" }).set(&jar, "q=1; Secure");
    try (Use{ .top = "null", .url = b ++ "/" }).set(&jar, "r=1; Secure; SameSite=None");
    try testing.expectEqual(3, jar.count());
}
