//! The jar's partitions (CHIPS; GitHub #235): a limit of its own for each, what a change is observable for, and what WebDriver sees of a page.
const std = @import("std");
const testing = std.testing;
const cookiestore = @import("cookiestore");
const CookieJar = cookiestore.CookieJar;
const PartitionKey = cookiestore.PartitionKey;

const url = "https://b.test/";

fn below(site: []const u8, has_cross_site_ancestor: bool) PartitionKey {
    var key: PartitionKey = .initBorrowed(site);
    key.has_cross_site_ancestor = has_cross_site_ancestor;
    return key;
}

fn set(jar: *CookieJar, line: []const u8, partition: ?PartitionKey) !cookiestore.StoreResult {
    return cookiestore.parseAndStoreCookie(testing.allocator, jar, line, "/", .{ .is_secure = true, .host = "b.test", .http_only_allowed = true, .partition = partition });
}

test "each partition of a host has the host's limit for itself (CHIPS 3.6; GitHub #235)" {
    var jar: CookieJar = .init(testing.allocator);
    defer jar.deinit();
    _ = try set(&jar, "open=1; Secure", null);
    _ = try set(&jar, "other=1; Secure; Partitioned", below("https://c.test", true));
    var line: [64]u8 = undefined;
    for (0..cookiestore.MAX_COOKIES_PER_DOMAIN + 5) |i| _ = try set(&jar, try std.fmt.bufPrint(&line, "n{d}=1; Secure; Partitioned", .{i}), below("https://a.test", true));
    try testing.expectEqual(cookiestore.MAX_COOKIES_PER_DOMAIN + 2, jar.count());
    for (0..cookiestore.MAX_COOKIES_PER_DOMAIN + 5) |i| _ = try set(&jar, try std.fmt.bufPrint(&line, "m{d}=1; Secure", .{i}), null);
    try testing.expectEqual(2 * cookiestore.MAX_COOKIES_PER_DOMAIN + 1, jar.count());
}

test "a partitioned cookie's change is for those of its partition (GitHub #235)" {
    var cookie = try cookiestore.Cookie.init(testing.allocator, "p", "1");
    defer cookie.deinit();
    cookie.secure = true;
    try cookie.setDomain("b.test");
    cookie.host_only = true;
    try cookie.setPartitionKey(below("https://a.test", true));
    const rows = [_]struct { ?PartitionKey, bool }{
        .{ null, false },                           .{ below("https://a.test", true), true },
        .{ below("https://a.test", false), false }, .{ below("https://c.test", true), false },
    };
    for (rows) |row| {
        try testing.expectEqual(row[1], cookiestore.observableFor(url, &cookie, .strict_or_less, row[0]));
        try testing.expectEqual(row[1], cookiestore.registrationObserves(url, &.{.{ .url = url, .name = null }}, &cookie, .strict_or_less, row[0]));
    }
}

test "a page's cookies are those of its partition too, for a driver (GitHub #235)" {
    var jar: CookieJar = .init(testing.allocator);
    defer jar.deinit();
    const own = below("https://b.test", false);
    _ = try set(&jar, "open=1; Secure", null);
    _ = try set(&jar, "own=1; Secure; Partitioned", own);
    _ = try set(&jar, "other=1; Secure; Partitioned", below("https://a.test", true));
    for ([_]struct { ?PartitionKey, usize }{ .{ null, 1 }, .{ own, 2 } }) |row| {
        var found = try cookiestore.webdriverAssociatedCookies(&jar, url, null, row[0]);
        defer {
            for (found.items) |*cookie| cookie.deinit();
            found.deinit(jar.allocator);
        }
        try testing.expectEqual(row[1], found.items.len);
    }
    try testing.expectEqual(2, cookiestore.webdriverDeleteCookies(&jar, url, null, own));
    try testing.expectEqual(1, jar.count());
}

test "a site's cookies go with its name and every host below it, a partitioned one from its partition alone (GitHub #1169)" {
    var jar: CookieJar = .init(testing.allocator);
    defer jar.deinit();
    const own = below("https://b.test", false);
    _ = try set(&jar, "open=1; Secure; HttpOnly", null);
    _ = try set(&jar, "wide=1; Domain=b.test; Path=/deep", null);
    _ = try set(&jar, "own=1; Secure; Partitioned", own);
    _ = try set(&jar, "other=1; Secure; Partitioned", below("https://a.test", true));
    for ([_]struct { []const u8, usize }{
        // Nothing of a site that only ends like it.
        .{ "https://ab.test/", 0 },
        .{ "https://test/", 0 },
        .{ "https://10.0.0.1/", 0 },
        .{ "https://deep.www.b.test/", 3 },
        .{ "https://b.test/", 0 },
    }) |row| try testing.expectEqual(row[1], try cookiestore.clearSiteCookies(testing.allocator, &jar, row[0], own));
    try testing.expectEqual(1, jar.count());
    try testing.expectEqual(1, try cookiestore.clearSiteCookies(testing.allocator, &jar, url, below("https://a.test", true)));
    // An address is a site of its own.
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &jar, "address=1", "/", .{ .is_secure = true, .host = "10.0.0.1", .http_only_allowed = true });
    try testing.expectEqual(1, try cookiestore.clearSiteCookies(testing.allocator, &jar, "https://10.0.0.1:8443/x", null));
    // Nor is what somebody has below a public suffix the business of who has that.
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &jar, "theirs=1", "/", .{ .is_secure = true, .host = "bucket.s3.amazonaws.com", .http_only_allowed = true });
    try testing.expectEqual(0, try cookiestore.clearSiteCookies(testing.allocator, &jar, "https://amazonaws.com/", null));
    try testing.expectEqual(1, try cookiestore.clearSiteCookies(testing.allocator, &jar, "https://bucket.s3.amazonaws.com/", null));
}
