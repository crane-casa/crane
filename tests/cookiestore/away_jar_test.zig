//! The jar of a page's process (GitHub #691; src/cookiestore/away.zig): it holds no
//! cookie, and says, sets and hears what the browser's jar does, by the same entry
//! points.
const std = @import("std");
const cookiestore = @import("cookiestore");
const ipc = @import("ipc");
const platform = @import("platform");
const testing = std.testing;
const CookieJar = cookiestore.CookieJar;

/// The two processes' ends, each read by a thread of its own.
const Two = struct {
    jar: CookieJar,
    browser: *ipc.Channel,
    relay: *cookiestore.CookieRelay,
    page: *ipc.Channel,
    channel: *cookiestore.CookieChannel,
    away: CookieJar,
    threads: [2]std.Thread = undefined,

    fn start(self: *Two) !void {
        const ends = try platform.newPageChannelPair();
        self.jar = .init(testing.allocator);
        self.away = .init(testing.allocator);
        self.browser = try .create(testing.allocator, ends[0], .browser);
        self.relay = try .create(testing.allocator, &self.jar, self.browser);
        self.page = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.page);
        self.channel.serve(&self.away);
        for (&self.threads, [_]*ipc.Channel{ self.browser, self.page }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    fn stop(self: *Two) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.browser.release();
        self.away.deinit();
        self.channel.destroy();
        self.page.release();
        self.jar.deinit();
    }
};

const secure: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = false };

fn expectHeader(jar: *CookieJar, options: cookiestore.RetrieveOptions, expected: []const u8) !void {
    const said = try cookiestore.generateCookieHeader(testing.allocator, jar, options);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

test "a page's process sets and reads its cookies in the browser's jar" {
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/a", .is_secure = true };
    // Nobody can say that there are none without asking.
    try testing.expect(cookiestore.http_integration.hasCookiesForHost(&two.away, "www.example.com"));
    try expectHeader(&two.away, seen, "");

    // document.cookie = '...'
    try testing.expectEqual(.stored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "one=1; Path=/", "/a", secure));
    try testing.expectEqual(.unchanged, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "one=1; Path=/", "/a", secure));
    try testing.expectEqual(.ignored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "hidden=1; HttpOnly", "/a", secure));
    try testing.expectEqual(.ignored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "wide=1; Domain=com", "/a", secure));
    // What the browser's own network set beside it.
    try testing.expectEqual(.stored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "sid=s; HttpOnly", "/", .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true }));
    try testing.expectEqual(0, two.away.cookies.items.len);
    try testing.expectEqual(2, two.jar.cookies.items.len);
    try expectHeader(&two.away, seen, "one=1");

    // cookieStore.set(), getAll(), delete()
    try cookiestore.setCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "two", .value = "2" });
    try testing.expectError(error.ValidationError, cookiestore.setCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "a=b", .value = "2" }));
    try testing.expectError(error.DomainError, cookiestore.setCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "x", .value = "2", .domain = "example.org" }));
    {
        var items = try cookiestore.queryCookies(testing.allocator, &two.away, "www.example.com", "/", null, .strict_or_less, null);
        defer {
            for (items.items) |*item| item.deinit();
            items.deinit(testing.allocator);
        }
        try testing.expectEqual(2, items.items.len);
        try testing.expectEqualStrings("one", items.items[0].name);
        try testing.expectEqualStrings("2", items.items[1].value);
    }
    try cookiestore.deleteCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "one" });
    try expectHeader(&two.away, seen, "two=2");

    // A partitioned cookie is seen from its partition alone.
    const partition: cookiestore.PartitionKey = .{ .top_level_site = "https://top.example", .has_cross_site_ancestor = true };
    var partitioned = secure;
    partitioned.partition = partition;
    try testing.expectEqual(.stored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "part=p; Secure; SameSite=None; Partitioned", "/", partitioned));
    try expectHeader(&two.away, seen, "two=2");
    var from_partition = seen;
    from_partition.partition_key = partition;
    try expectHeader(&two.away, from_partition, "two=2; part=p");

    // Clear-Site-Data: "cookies"
    try testing.expectEqual(2, try cookiestore.clearSiteCookies(testing.allocator, &two.away, "https://www.example.com/", null));
    try testing.expectEqual(1, two.jar.cookies.items.len);
}

const Told = struct {
    text: [512]u8 = undefined,
    len: usize = 0,
    changes: std.atomic.Value(u32) = .init(0),

    fn changed(context: ?*anyopaque, change_type: cookiestore.CookieChangeType, cookie: *const cookiestore.Cookie) void {
        const self: *Told = @ptrCast(@alignCast(context.?));
        const more = std.fmt.bufPrint(self.text[self.len..], "{t} {s}={s} of {s}{s} {t};", .{ change_type, cookie.name, cookie.value, cookie.domain orelse "-", cookie.path, cookie.same_site }) catch return;
        self.len += more.len;
        _ = self.changes.fetchAdd(1, .release);
    }
};

test "whoever hears a page's jar is told of what anybody changed that script may see, before the change is answered" {
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var told: Told = .{};
    var hearer: cookiestore.jar.Hearer = .{ .hook = .{ .callback = Told.changed, .context = &told } };
    two.away.hear(&hearer);
    two.away.wantsChanges(true);

    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "one=1; Path=/p; SameSite=Lax", "/", secure);
    // Its own change was said before the answer to it.
    try testing.expectEqual(1, told.changes.load(.acquire));
    // Another page's, and the network's; and one that no script may know of.
    const network: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "sid=s; HttpOnly", "/", network);
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "one=; Path=/p; Max-Age=0", "/", network);
    // What was said is heard before what is asked next is answered.
    try expectHeader(&two.away, .{ .host = "www.example.com" }, "");
    try testing.expectEqualStrings("changed one=1 of www.example.com/p lax;deleted one= of www.example.com/p unset;", told.text[0..told.len]);

    // Nobody listens any more, and nothing is said.
    two.away.wantsChanges(false);
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "late=1", "/", secure);
    two.away.stopHearing(&hearer);
    try testing.expectEqual(2, told.changes.load(.acquire));
}

test "a jar whose browser has gone says so, and stands still for nobody" {
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    two.browser.close();
    try testing.expectError(error.BrowserGone, cookiestore.generateCookieHeader(testing.allocator, &two.away, .{ .host = "a.example" }));
    try testing.expectError(error.BrowserGone, cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "a=b", "/", secure));
}
