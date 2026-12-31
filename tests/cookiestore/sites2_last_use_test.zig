//! How often the time of a cookie's last use is written to the profile directory (GitHub #2344).
//!
//! The jar asks for that time alone when a site has more cookies than it may, or the jar is full, to let the one go that was used least recently. There a day is as good
//! as a second. So a cookie that a page is asked for all day costs one write, and what stands on the disk is never more than a day behind.
const std = @import("std");
const testing = std.testing;
const cookiestore = @import("cookiestore");
const CookiePersistence = cookiestore.storage_integration.CookiePersistence;

test "the last use of a cookie is written once a day at most, and is no more than a day behind" {
    var jar = cookiestore.CookieJar.init(testing.allocator);
    defer jar.deinit();
    // (Nothing is committed here: neither the platform nor the storage sequence is asked.)
    const kept = try CookiePersistence.create(testing.allocator, undefined, null, undefined, &jar);
    defer kept.destroy();
    jar.persistence = kept;
    defer jar.persistence = null;
    const url = cookiestore.RequestUrl.of("https://a.test/").?;
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &jar, "a=1; Max-Age=8000000", url.path, .{ .is_secure = true, .host = url.host, .http_only_allowed = true });
    try testing.expectEqual(@as(usize, 1), kept.num_pending);
    const cookie = &jar.cookies.items[0];
    for ([_]struct { hours: i64, written: usize }{
        .{ .hours = 0, .written = 0 },
        .{ .hours = 1, .written = 0 },
        .{ .hours = 23, .written = 0 },
        .{ .hours = 25, .written = 1 },
        // Written: the day begins again.
        .{ .hours = 0, .written = 0 },
    }) |case| {
        errdefer std.debug.print("{d} hours after the last write\n", .{case.hours});
        const before = kept.num_pending;
        cookie.persisted_access_time -= case.hours * std.time.ms_per_hour;
        const written_at = cookie.persisted_access_time;
        var got = try jar.retrieve(.{ .host = "a.test", .is_secure = true });
        defer {
            for (got.items) |*one| one.deinit();
            got.deinit(testing.allocator);
        }
        try testing.expectEqual(@as(usize, 1), got.items.len);
        try testing.expectEqual(case.written, kept.num_pending - before);
        if (case.written == 0) cookie.persisted_access_time = written_at + case.hours * std.time.ms_per_hour;
        try testing.expect(cookie.last_access_time - cookie.persisted_access_time < std.time.ms_per_day);
    }
}
