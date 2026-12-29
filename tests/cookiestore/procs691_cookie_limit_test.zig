//! How many cookies one site has (GitHub #2199): a hundred and eighty, which it can count on in Chrome and Firefox. The specification asks for fifty at
//! least and names no upper bound (RFC 6265bis, "Limits"), and a site with more of them lost a login or a consent among the rest.
//!
//! Of 250 that a page sets, Chrome 160 keeps 157, for it goes down to 150 once there are more than 180; Firefox 162 the same where requests go
//! out in between; Safari 27.3 all of them. Here one goes for each that is too many, so a site always has the hundred and eighty.
const std = @import("std");
const testing = std.testing;
const cookiestore = @import("cookiestore");
const CookieJar = cookiestore.CookieJar;

fn set(jar: *CookieJar, comptime format: []const u8, args: anytype) !void {
    var line: [64]u8 = undefined;
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, jar, try std.fmt.bufPrint(&line, format, args), "/", .{ .is_secure = true, .host = "many.test", .http_only_allowed = true });
}

fn has(jar: *const CookieJar, comptime format: []const u8, args: anytype) !bool {
    var name: [64]u8 = undefined;
    const wanted = try std.fmt.bufPrint(&name, format, args);
    for (jar.cookies.items) |cookie| if (std.mem.eql(u8, cookie.name, wanted)) return true;
    return false;
}

test "a site keeps a hundred and eighty cookies, and of more the ones without Secure go first, those used longest ago before the others" {
    var jar: CookieJar = .init(testing.allocator);
    defer jar.deinit();
    for (0..80) |i| try set(&jar, "safe{d}=1; Secure", .{i});
    for (0..100) |i| try set(&jar, "plain{d}=1", .{i});
    try testing.expectEqual(180, jar.count());
    // Three more: the three that nobody has used since, though others are older.
    for (jar.cookies.items) |*cookie| cookie.last_access_time += if (std.mem.startsWith(u8, cookie.name, "plain4")) 0 else 1000;
    for (0..3) |i| try set(&jar, "more{d}=1; Secure", .{i});
    try testing.expectEqual(180, jar.count());
    for (0..80) |i| try testing.expect(try has(&jar, "safe{d}", .{i}));
    for (0..3) |i| try testing.expect(try has(&jar, "more{d}", .{i}));
    var left: usize = 0;
    for (0..100) |i| left += @intFromBool(try has(&jar, "plain{d}", .{i}));
    try testing.expectEqual(97, left);
    // (`plain4` and `plain40` to `plain49`, in the order in which they were made.)
    for ([_]usize{ 4, 40, 41 }) |i| try testing.expect(!try has(&jar, "plain{d}", .{i}));
}
