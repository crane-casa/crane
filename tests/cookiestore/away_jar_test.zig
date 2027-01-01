//! The jar of a page's process (GitHub #691; src/cookiestore/away.zig): it holds no
//! cookie, and says, sets and hears what the browser's jar does, by the same entry
//! points.
const std = @import("std");
const cookiestore = @import("cookiestore");
const ipc = @import("ipc");
const platform = @import("platform");
const give_up = @import("give_up");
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

test "a cookie of a response is a page's process's to store where a client made the response, and no other" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/", .is_secure = true };
    const response: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    // It says that it has one: what script may not set is not set.
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "hidden=1; HttpOnly", "/", response);
    try expectHeader(&two.away, seen, "");
    try testing.expectEqual(0, two.jar.cookies.items.len);
    // A client's answer has one, and no more.
    two.relay.grant(1);
    for ([_][]const u8{ "sid=1; HttpOnly", "more=1; HttpOnly" }) |line| _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, line, "/", response);
    try expectHeader(&two.away, seen, "");
    try testing.expectEqual(1, two.jar.cookies.items.len);
    try testing.expectEqualStrings("sid", two.jar.cookies.items[0].name);
}

test "a page's process sets and reads its cookies in the browser's jar" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/a", .is_secure = true };
    // Nobody can say that there are none without asking.
    try testing.expect(cookiestore.http_integration.hasCookiesForHost(&two.away, "www.example.com"));
    try expectHeader(&two.away, seen, "");

    // document.cookie = '...', which nobody waits for; and what may not be set is not.
    for ([_][]const u8{ "one=1; Path=/", "one=1; Path=/", "hidden=1; HttpOnly", "wide=1; Domain=com" }) |line| {
        try testing.expectEqual(.said, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, line, "/a", secure));
    }
    try expectHeader(&two.away, seen, "one=1");
    try testing.expectEqual(1, two.jar.cookies.items.len);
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
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "part=p; Secure; SameSite=None; Partitioned", "/", partitioned);
    try expectHeader(&two.away, seen, "two=2");
    var from_partition = seen;
    from_partition.partition_key = partition;
    try expectHeader(&two.away, from_partition, "two=2; part=p");
}

test "what no jar takes is not said to the browser's process, however long a script has made it" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const long: [4096]u8 = @splat('a');
    for ([_][]const u8{ "a=" ++ long, "a" ++ long ++ "=", long ++ "a; Path=/", "a=\x01", "", "; Path=/" }) |line| {
        try testing.expectEqual(.ignored, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, line, "/", secure));
    }
    const set = cookiestore.setCookie;
    try testing.expectError(error.ValidationError, set(testing.allocator, &two.away, "www.example.com", .{ .name = "a", .value = &long }));
    try testing.expectError(error.DomainError, set(testing.allocator, &two.away, "www.example.com", .{ .name = "a", .value = "1", .domain = &long }));
    try testing.expectError(error.PathError, set(testing.allocator, &two.away, "www.example.com", .{ .name = "a", .value = "1", .path = "/" ++ long }));
    try testing.expectEqual(0, two.page.sent.load(.acquire));
    // An attribute that is too long is left out alone, as in one process.
    try testing.expectEqual(.said, try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "one=1; Path=/" ++ long ++ "; Secure", "/", secure));
    try expectHeader(&two.away, .{ .host = "www.example.com", .path = "/", .is_secure = true }, "one=1");
    try testing.expectEqualStrings("/", two.jar.cookies.items[0].path);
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
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var told: Told = .{};
    var hearer: cookiestore.jar.Hearer = .{ .hook = .{ .callback = Told.changed, .context = &told } };
    two.away.hear(&hearer);
    two.away.wantsChanges(true);

    try cookiestore.setCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "one", .value = "1", .path = "/p", .same_site = .lax });
    // Its own change was said before the answer to it.
    try testing.expectEqual(1, told.changes.load(.acquire));
    // Another page's, and the network's; and one that no script may know of.
    const network: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "sid=s; HttpOnly", "/", network);
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "one=; Path=/p; Max-Age=0", "/", network);
    // What was said is heard before what is asked next is answered.
    try expectHeader(&two.away, .{ .host = "www.example.com", .path = "/elsewhere" }, "");
    try testing.expectEqualStrings("changed one=1 of www.example.com/p lax;deleted one= of www.example.com/p unset;", told.text[0..told.len]);

    // Nobody listens any more, and nothing is said.
    two.away.wantsChanges(false);
    try cookiestore.setCookie(testing.allocator, &two.away, "www.example.com", .{ .name = "late", .value = "1" });
    two.away.stopHearing(&hearer);
    try testing.expectEqual(2, told.changes.load(.acquire));
}

test "what document.cookie said is said again without a question until something has changed" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const network: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/a", .is_secure = true };
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, "one=1", "/", network);

    try expectHeader(&two.away, seen, "one=1");
    const asked = two.page.sent.load(.monotonic);
    for (0..100) |_| try expectHeader(&two.away, seen, "one=1");
    try testing.expectEqual(asked, two.page.sent.load(.monotonic));
    // Another document's cookies are another question, and each has its answer.
    var other = seen;
    other.host = "elsewhere.example";
    for (0..100) |_| {
        try expectHeader(&two.away, other, "");
        try expectHeader(&two.away, seen, "one=1");
    }
    try testing.expectEqual(asked + 1, two.page.sent.load(.monotonic));

    // Its own write is seen at once, though nobody waited for it.
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "own=2", "/", secure);
    try expectHeader(&two.away, seen, "one=1; own=2");
    // Another's, once the page has heard anything that was said behind it. A cookie that script may not
    // see takes the place of one that it saw.
    for ([_][2][]const u8{ .{ "three=3", "one=1; own=2; three=3" }, .{ "one=hidden; HttpOnly", "own=2; three=3" } }) |step| {
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, step[0], "/", network);
        var items = try cookiestore.queryCookies(testing.allocator, &two.away, "nobody.example", "/", null, .strict_or_less, null);
        items.deinit(testing.allocator);
        try expectHeader(&two.away, seen, step[1]);
    }
    // One that expires is not said beyond its time, though nobody says that it has gone.
    _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "brief=4; Max-Age=1", "/", secure);
    try expectHeader(&two.away, seen, "own=2; three=3; brief=4");
    const until: give_up.Deadline = .default();
    while (true) {
        const said = try cookiestore.generateCookieHeader(testing.allocator, &two.away, seen);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "own=2; three=3")) break;
        try testing.expectEqualStrings("own=2; three=3; brief=4", said);
        if (until.expired()) return error.StillSaid;
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    }
}

test "a jar whose browser has gone says so, and stands still for nobody" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    two.browser.close();
    try testing.expectError(error.BrowserGone, cookiestore.generateCookieHeader(testing.allocator, &two.away, .{ .host = "a.example" }));
    try testing.expectError(error.BrowserGone, cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "a=b", "/", secure));
}

test "whoever reads and changes the browser's jar himself finds what a page has set, and the page knows of his change, once it has caught up" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/", .is_secure = true };
    for (0..200) |_| {
        for ([_][]const u8{ "one=1; Path=/", "two=2; Path=/" }) |line| _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, line, "/", secure);
        two.channel.catchUp();
        try testing.expectEqual(2, two.jar.cookies.items.len);
        try expectHeader(&two.away, seen, "one=1; two=2");
        for ([_][]const u8{ "one", "two" }) |name| try cookiestore.deleteCookie(testing.allocator, &two.jar, "www.example.com", .{ .name = name });
        two.channel.catchUp();
        try expectHeader(&two.away, seen, "");
    }
}

/// What a script reads in the page's process, beside what it would read in one process, where `jar` is.
fn expectSame(jar: *CookieJar, away: *CookieJar, options: cookiestore.RetrieveOptions) !void {
    const said = try cookiestore.generateCookieHeader(testing.allocator, jar, options);
    defer testing.allocator.free(said);
    try expectHeader(away, options, said);
}

test "a page that sets one cookie again and again, and reads it each time, asks the browser for it once" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/", .is_secure = true };
    const network: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    for ([_][]const u8{ "sid=s; HttpOnly", "first=1", "a-longer-path=2; Path=/" }) |line| _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, line, "/", network);
    var line: [64]u8 = undefined;
    var text: [64]u8 = undefined;
    // (As many digits, and more.)
    for (0..1000) |i| {
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, try std.fmt.bufPrint(&line, "count= {d} ; path=/", .{i * i}), "/", secure);
        try expectHeader(&two.away, seen, try std.fmt.bufPrint(&text, "first=1; a-longer-path=2; count={d}", .{i * i}));
    }
    // Each line is said, and there was one question.
    try testing.expectEqual(1001, two.page.sent.load(.monotonic));
    try testing.expectEqual(1, two.browser.sent.load(.monotonic));
    two.channel.catchUp();
    try expectSame(&two.jar, &two.away, seen);
    try testing.expectEqual(4, two.jar.cookies.items.len);

    // Several by turns are asked for once each.
    const before = two.page.sent.load(.monotonic);
    for (0..100) |i| for ([_][]const u8{ "a", "bb", "ccc" }) |name| {
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, try std.fmt.bufPrint(&line, "{s}={d}; Max-Age=1000", .{ name, i * 7 }), "/", secure);
        const said = try cookiestore.generateCookieHeader(testing.allocator, &two.away, seen);
        defer testing.allocator.free(said);
        try testing.expect(std.mem.indexOf(u8, said, try std.fmt.bufPrint(&text, "; {s}={d}", .{ name, i * 7 })) != null);
    };
    try testing.expectEqual(before + 300 + 3, two.page.sent.load(.monotonic));
    two.channel.catchUp();
    try expectSame(&two.jar, &two.away, seen);
}

test "a line that the browser took before, and another now, is what the browser makes of it" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const network: cookiestore.StoreOptions = .{ .is_secure = true, .host = "www.example.com", .http_only_allowed = true };
    var insecure = secure;
    insecure.is_secure = false;
    // What comes between two of the page's lines, and what the second is then: refused, for a cookie that script may not replace, or
    // that is Secure; and taken, for one that has gone meanwhile and comes last from then on.
    for ([_]struct { []const u8, []const u8 }{
        .{ "own=hidden; HttpOnly; Path=/", "first=1" },
        .{ "own=secure; Secure; Domain=example.com", "own=1; first=1" },
        .{ "own=; Max-Age=0; Path=/", "first=1; own=2" },
        .{ "own=theirs; Path=/", "own=2; first=1" },
    }) |step| {
        var two: Two = undefined;
        try two.start();
        defer two.stop();
        const seen: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/", .is_secure = false };
        for ([_][]const u8{ "own=0; path=/", "first=1; path=/" }) |line| _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, line, "/", insecure);
        try expectHeader(&two.away, seen, "own=0; first=1");
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "own=1; path=/", "/", insecure);
        try expectHeader(&two.away, seen, "own=1; first=1");
        two.channel.catchUp();
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, step[0], "/", network);
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "own=2; path=/", "/", insecure);
        // (Whatever has come by now of what the browser says: it is known behind this.)
        two.channel.catchUp();
        try expectHeader(&two.away, seen, step[1]);
        try expectSame(&two.jar, &two.away, seen);
    }
}

test "a line that a frame has set before, and may not set any more, is in no other document's cookies" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    // The page that is its own site's, and a frame of that site below another one, in one process.
    const page: cookiestore.RetrieveOptions = .{ .host = "www.example.com", .path = "/", .is_secure = true };
    const below: cookiestore.PartitionKey = .{ .top_level_site = "https://top.example", .has_cross_site_ancestor = true };
    var of_the_frame = secure;
    of_the_frame.partition = below;
    for (0..50) |_| {
        try two.jar.control(null, null, .allow);
        two.channel.catchUp();
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "a=1; path=/", "/", of_the_frame);
        try expectHeader(&two.away, page, "a=1");
        try two.jar.control("https://top.example", null, .block);
        two.channel.catchUp();
        try expectHeader(&two.away, page, "a=1");
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, "a=2; path=/", "/", of_the_frame);
        try expectHeader(&two.away, page, "a=1");
    }
}

test "whatever a page, its server and other pages set, a page's process reads what it would read beside the jar" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    try expectSameInEachOf(testing.random_seed, .nothing);
}

test "nor does it read another thing where the browser keeps a site's cookies from its frames below other sites, and says so at any time" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    try expectSameInEachOf(testing.random_seed, .who_has_them);
}

// (GitHub #2467: 985 of the 7,500 texts of this row are the copy's. A row has 1,300, as a rule.)
test "a row of steps in which the copy has seldom an answer is as good as any" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    try expectSameInEachOf(2128038993, .nothing);
}

/// What a client says of the browser's cookies in between (`CookieJar.control`), and who the document is that uses them.
const Controls = struct {
    random: std.Random,
    /// Of the document (same_site.partitionOf): null for a page that is its own site's.
    user: ?cookiestore.PartitionKey = null,
    /// The process has two of them, which take turns: what one may not set is still the other's.
    both: [2]?cookiestore.PartitionKey = @splat(null),

    const sites = [_][]const u8{ "https://top.example", "https://other.example" };

    fn another(self: *Controls) void {
        self.both[self.random.uintLessThan(usize, 2)] = if (self.random.uintLessThan(u8, 4) == 0) null else .{
            .top_level_site = sites[self.random.uintLessThan(usize, sites.len)],
            .has_cross_site_ancestor = self.random.uintLessThan(u8, 4) != 0,
            .has_storage_access = self.random.uintLessThan(u8, 4) == 0,
        };
        self.next();
    }

    fn next(self: *Controls) void {
        self.user = self.both[self.random.uintLessThan(usize, 2)];
    }

    /// The same is said to each of `jars`.
    fn say(self: *Controls, jars: []const *CookieJar) !void {
        const site: ?[]const u8 = if (self.random.boolean()) sites[self.random.uintLessThan(usize, sites.len)] else null;
        const domain: ?[]const u8 = if (self.random.boolean()) "example.com" else null;
        const access: cookiestore.CookieAccess = if (self.random.boolean()) .allow else .block;
        for (jars) |jar| try jar.control(site, domain, access);
    }
};

/// The steps are drawn with `seed`, and so is what a client says in between.
fn expectSameInEachOf(seed: u32, clients_say: enum { nothing, who_has_them }) !void {
    errdefer std.debug.print("the steps are drawn with seed {d}\n", .{seed});
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    // (Apart from the steps, which are a row's own whatever is said.)
    var others: std.Random.DefaultPrng = .init(~@as(u64, seed));
    var controls: Controls = .{ .random = others.random() };
    var kept_from: usize = 0;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    // The same in one process.
    var alone: CookieJar = .init(testing.allocator);
    defer alone.deinit();

    const hosts = [_][]const u8{ "www.example.com", "example.com" };
    const paths = [_][]const u8{ "/", "/a/b" };
    const names = [_][]const u8{ "a", "b", "__Host-c", "" };
    const attributes = [_][]const u8{ "", "; path=/", "; Path=/a", "; domain=example.com; path=/", "; Secure", "; Secure; Path=/", "; SameSite=Strict", "; Max-Age=0", "; max-age=9000", "; Max-Age=0; Path=/", "; HttpOnly", "; domain=com" };
    var line: [128]u8 = undefined;
    var from_the_copy: usize = 0;
    // The document that sets and reads is the same one for a while, and so are the name and the attributes.
    var host = hosts[0];
    var path = paths[0];
    var is_secure = true;
    var name = names[0];
    var attribute = attributes[1];
    var steps: usize = 0;
    // (About 1,300 of 7,500 texts are the copy's. A row says something of it with a thousand, and how soon it has those is chance.)
    while (steps < 10_000 or from_the_copy < 1_000) : (steps += 1) {
        if (steps == 100_000) return error.TheCopySaysNothing;
        if (clients_say == .who_has_them) {
            if (controls.random.uintLessThan(u8, 40) == 0) controls.another() else controls.next();
            if (controls.random.uintLessThan(u8, 40) == 0) attribute = "; Secure; SameSite=None; Partitioned; path=/";
            if (controls.random.uintLessThan(u8, 20) == 0) {
                two.channel.catchUp();
                try controls.say(&.{ &two.jar, &alone });
                two.channel.catchUp();
            }
            kept_from += @intFromBool(try alone.blocks(controls.user, host));
        }
        switch (random.uintLessThan(u8, 40)) {
            0 => host = hosts[random.uintLessThan(usize, hosts.len)],
            1 => path = paths[random.uintLessThan(usize, paths.len)],
            2 => is_secure = random.boolean(),
            3...5 => name = names[random.uintLessThan(usize, names.len)],
            6...8 => attribute = attributes[random.uintLessThan(usize, attributes.len)],
            else => {},
        }
        const from_network = random.uintLessThan(u8, 12) == 0;
        const text = try std.fmt.bufPrint(&line, "{s}={d}{s}", .{ name, random.uintLessThan(u32, if (random.boolean()) 10 else 100_000), if (from_network) attributes[random.uintLessThan(usize, attributes.len)] else attribute });
        const options: cookiestore.StoreOptions = .{ .is_secure = is_secure, .host = host, .http_only_allowed = from_network, .partition = controls.user };
        if (from_network) {
            // (After what the page has said, and before it says more: in one process they have an order.)
            two.channel.catchUp();
            _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.jar, text, path, options);
            two.channel.catchUp();
        } else _ = try cookiestore.parseAndStoreCookie(testing.allocator, &two.away, text, path, options);
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, &alone, text, path, options);
        if (random.uintLessThan(u8, 4) == 0) continue;
        const before = two.page.sent.load(.monotonic);
        try expectSame(&alone, &two.away, .{ .host = host, .path = path, .is_secure = is_secure, .partition_key = controls.user });
        from_the_copy += @intFromBool(two.page.sent.load(.monotonic) == before);
    }
    if (clients_say == .who_has_them) try testing.expect(kept_from > 100);
}

/// What the browser's own network sets while a page does something else: lines drawn with `seed`.
const Network = struct {
    jar: *CookieJar,
    seed: u64,
    failed: ?anyerror = null,

    fn run(self: *Network) void {
        self.set() catch |err| {
            self.failed = err;
        };
    }

    fn set(self: *Network) !void {
        var prng: std.Random.DefaultPrng = .init(self.seed);
        const random = prng.random();
        var buffer: [128]u8 = undefined;
        var controls: Controls = .{ .random = random };
        for (0..random.uintLessThan(usize, 30)) |_| {
            if (random.uintLessThan(u8, 10) == 0) try controls.say(&.{self.jar});
            _ = try cookiestore.parseAndStoreCookie(testing.allocator, self.jar, try drawnLine(random, &buffer), "/", .{ .is_secure = random.boolean(), .host = drawnHost(random), .http_only_allowed = true });
        }
    }
};

fn drawnHost(random: std.Random) []const u8 {
    return if (random.boolean()) "www.example.com" else "example.com";
}

fn drawnLine(random: std.Random, buffer: []u8) ![]const u8 {
    const names = [_][]const u8{ "a", "b", "c" };
    const attributes = [_][]const u8{ "; path=/", "; path=/", "; path=/a", "; domain=example.com; path=/", "; Secure; path=/", "; Max-Age=0; path=/", "; HttpOnly; path=/" };
    return std.fmt.bufPrint(buffer, "{s}={d}{s}", .{ names[random.uintLessThan(usize, names.len)], random.uintLessThan(u32, 1000), attributes[random.uintLessThan(usize, attributes.len)] });
}

test "a page that sets and reads cookies while the network sets others has what the browser has once it has caught up" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const seed = testing.random_seed;
    errdefer std.debug.print("the lines are drawn with seed {d}; their order is the threads'\n", .{seed});
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var controls: Controls = .{ .random = random };
    var buffer: [128]u8 = undefined;
    var rounds: usize = 0;
    // How often the page had the text already, and had been told of nothing since.
    var from_the_copy: usize = 0;
    while (rounds < 200 or from_the_copy < 20) : (rounds += 1) {
        if (rounds == 10_000) return error.TheCopySaysNothing;
        var network: Network = .{ .jar = &two.jar, .seed = random.int(u64) };
        const thread: std.Thread = try .spawn(.{}, Network.run, .{&network});
        const line = drawnLine(random, &buffer);
        const host = drawnHost(random);
        const is_secure = random.boolean();
        const lines = random.uintLessThan(usize, 20);
        controls.another();
        const page = page: {
            defer thread.join();
            break :page sets(&two.away, try line, host, controls.user, is_secure, lines, random);
        };
        try page;
        if (network.failed) |err| return err;
        two.channel.catchUp();
        const before = two.page.sent.load(.monotonic);
        try expectSame(&two.jar, &two.away, .{ .host = host, .path = "/a", .is_secure = is_secure, .partition_key = controls.user });
        from_the_copy += @intFromBool(two.page.sent.load(.monotonic) == before);
        for ([_][]const u8{ "www.example.com", "example.com" }) |each| for ([_]bool{ false, true }) |secured| for ([_][]const u8{ "/", "/a" }) |path| {
            try expectSame(&two.jar, &two.away, .{ .host = each, .path = path, .is_secure = secured, .partition_key = controls.user });
        };
    }
}

/// A script of the document at `host` says one line `lines` times, each with another value, and reads what there is now and then.
fn sets(away: *CookieJar, line: []const u8, host: []const u8, user: ?cookiestore.PartitionKey, is_secure: bool, lines: usize, random: std.Random) !void {
    const name = line[0..std.mem.indexOfScalar(u8, line, '=').?];
    const attributes = line[std.mem.indexOfScalar(u8, line, ';').?..];
    for (0..lines) |i| {
        var buffer: [128]u8 = undefined;
        _ = try cookiestore.parseAndStoreCookie(testing.allocator, away, try std.fmt.bufPrint(&buffer, "{s}={d}{s}", .{ name, i, attributes }), "/", .{ .is_secure = is_secure, .host = host, .http_only_allowed = false, .partition = user });
        if (random.uintLessThan(u8, 3) == 0) continue;
        testing.allocator.free(try cookiestore.generateCookieHeader(testing.allocator, away, .{ .host = host, .path = "/a", .is_secure = is_secure, .partition_key = user }));
    }
}
