//! A Domain attribute that names an IP address host says no more than none
//! (GitHub #234): the cookie is host-only. Chrome 159, Firefox 161 and Safari
//! 27.3 do so: after `a=b; Domain=127.0.0.1` and then `a=c` from
//! http://127.0.0.1, each sends `a=c` alone.
const std = @import("std");
const cookiestore = @import("cookiestore");
const testing = std.testing;

fn store(jar: *cookiestore.CookieJar, host: []const u8, header: []const u8) !cookiestore.StoreResult {
    return cookiestore.parseAndStoreCookie(testing.allocator, jar, header, "/", .{ .is_secure = true, .host = host, .http_only_allowed = true });
}

test "a Domain attribute naming the address host makes a host-only cookie, the same one as without it" {
    for ([_]struct { host: []const u8, domain: []const u8 }{
        .{ .host = "127.0.0.1", .domain = "127.0.0.1" },
        .{ .host = "192.0.2.7", .domain = ".192.0.2.7" },
        .{ .host = "[::1]", .domain = "[::1]" },
    }) |case| {
        var jar = cookiestore.CookieJar.init(testing.allocator);
        defer jar.deinit();
        const header = try std.fmt.allocPrint(testing.allocator, "a=b; Domain={s}", .{case.domain});
        defer testing.allocator.free(header);
        try testing.expectEqual(cookiestore.StoreResult.stored, try store(&jar, case.host, header));
        try testing.expect(jar.cookies.items[0].host_only);
        try testing.expectEqualStrings(case.host, jar.cookies.items[0].domain.?);
        try testing.expectEqual(cookiestore.StoreResult.stored, try store(&jar, case.host, "a=c"));
        try testing.expectEqual(@as(usize, 1), jar.cookies.items.len);
        try testing.expectEqualStrings("c", jar.cookies.items[0].value);
    }
}

test "a Domain attribute naming another address is refused, and one naming a host's domain is a Domain cookie" {
    var jar = cookiestore.CookieJar.init(testing.allocator);
    defer jar.deinit();
    try testing.expectEqual(cookiestore.StoreResult.ignored, try store(&jar, "127.0.0.1", "a=b; Domain=127.0.0.2"));
    try testing.expectEqual(cookiestore.StoreResult.ignored, try store(&jar, "127.0.0.1", "a=b; Domain=0.0.1"));
    for ([_][]const u8{ "[::2]", "[::1", "[", "[]", "[::1].example", "[::g]" }) |domain| {
        const header = try std.fmt.allocPrint(testing.allocator, "a=b; Domain={s}", .{domain});
        defer testing.allocator.free(header);
        try testing.expectEqual(cookiestore.StoreResult.ignored, try store(&jar, "[::1]", header));
    }
    try testing.expectEqual(cookiestore.StoreResult.stored, try store(&jar, "www.example.com", "a=b; Domain=example.com"));
    try testing.expect(!jar.cookies.items[0].host_only);
}

test "the Cookie Store API's domain follows the same rule: one cookie, whose expiry deletes it" {
    var jar = cookiestore.CookieJar.init(testing.allocator);
    defer jar.deinit();
    var observer = cookiestore.CookieChangeObserver.init(testing.allocator);
    defer observer.deinit();
    try cookiestore.setCookie(testing.allocator, &jar, "127.0.0.1", .{ .name = "a", .value = "b", .domain = "127.0.0.1" });
    try testing.expectEqual(@as(usize, 1), jar.cookies.items.len);
    try testing.expect(jar.cookies.items[0].host_only);
    // Expired: a deletion, since the cookie was there.
    try cookiestore.setCookieObserved(testing.allocator, &jar, &observer, "127.0.0.1", .{ .name = "a", .value = "", .domain = "127.0.0.1", .expires = 0 });
    try testing.expectEqual(@as(usize, 0), jar.cookies.items.len);
    try testing.expectEqual(@as(usize, 1), observer.pending_changes.items.len);
}
