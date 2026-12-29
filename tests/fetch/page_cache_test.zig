//! The HTTP cache of a page's process is the browser's (src/fetch/network/relay_cache.zig; GitHub #691): the page asks for every request, and what a stored response answers never
//! reaches the network. The page's process keeps none of it. A fetch gives what it gives in one process (hc1_fetch_job_cache_test.zig, orb1_fetch_job_test.zig).

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const network = fetch.network;
const InternalRequest = fetch.internal.InternalRequest;
const Rig = @import("page_network_rig").Rig;
const Heard = @import("page_network_rig").Heard;
const HoldServer = @import("netthread1_hold_server.zig").HoldServer;
const Server = @import("page_server.zig").Server;

const allocator = testing.allocator;

const big = blk: {
    @setEvalBranchQuota(20_000);
    var bytes: [8192]u8 = undefined;
    for (&bytes, 0..) |*byte, i| byte.* = @truncate(i *% 31 +% (i >> 8));
    break :blk bytes;
};
const big_times = 640;

fn answerTo(asked: *const Server.Asked) Server.Answer {
    if (asked.of("/fresh")) return .{ .fields = "Cache-Control: max-age=600\r\nX-Is: first\r\nSet-Cookie: once=1\r\n", .body = "fresh" };
    if (asked.of("/checked")) return if (asked.has("If-None-Match: \"v1\""))
        .{ .status = "304 Not Modified", .fields = "ETag: \"v1\"\r\nX-Is: second\r\nSet-Cookie: again=1\r\n" }
    else
        .{ .fields = "Cache-Control: no-cache\r\nETag: \"v1\"\r\nX-Is: first\r\n", .body = "checked" };
    if (asked.of("/vary")) return .{ .fields = "Cache-Control: max-age=600\r\nVary: Cookie\r\n", .body = "vary" };
    if (asked.of("/none")) return .{ .fields = "Cache-Control: no-store\r\n", .body = "none" };
    if (asked.of("/html")) return .{ .fields = "Cache-Control: max-age=600\r\nContent-Type: text/html\r\nX-Content-Type-Options: nosniff\r\n", .body = "<!DOCTYPE html><title>secret</title>" };
    if (asked.of("/text")) return .{ .fields = "Cache-Control: max-age=600\r\nContent-Type: text/plain\r\n", .body = "a text" };
    if (asked.of("/script")) return .{ .fields = "Cache-Control: max-age=600\r\nContent-Type: text/javascript\r\n", .body = "f()" };
    if (asked.of("/big")) return .{ .fields = "Cache-Control: max-age=600\r\n", .body = &big, .times = big_times };
    return .{ .status = "404 Not Found" };
}

const Fixture = struct {
    server: Server,
    rig: Rig,

    fn init(self: *Fixture) !void {
        try self.server.start(answerTo);
        errdefer self.server.stop();
        try self.rig.init(.{});
    }

    fn deinit(self: *Fixture) void {
        self.rig.deinit();
        self.server.stop();
    }

    fn request(self: *Fixture, path: []const u8) !*InternalRequest {
        var url_buf: [64]u8 = undefined;
        const made = try InternalRequest.init(allocator, try self.server.url(&url_buf, "", path));
        errdefer made.deinit();
        try made.setOrigin("http://a.test");
        made.network = &self.rig.page;
        made.cookie_jar = &self.rig.no_jar;
        made.credentials_mode = .include;
        made.network_partition_key = try allocator.dupe(u8, "http://a.test");
        // (As a client of the browser reads: nothing is checked of its response but what these tests check.)
        made.mode = .navigate;
        made.destination = .document;
        return made;
    }

    /// `asked`'s response, on a thread that waits; `asked` goes.
    fn fetchWith(_: *Fixture, asked: *InternalRequest) !*fetch.internal.InternalResponse {
        defer asked.deinit();
        var result = try fetch.algorithms.fetch(allocator, asked, .{});
        result.timing_info.deinit();
        return result.response;
    }

    fn expect(self: *Fixture, asked: *InternalRequest, body: []const u8, state: fetch.internal.response.CacheState) !void {
        const response = try self.fetchWith(asked);
        defer response.deinit();
        try testing.expectEqual(200, response.status);
        try testing.expectEqualStrings(body, response.body.?.getBytes());
        try testing.expectEqual(state, response.cache_state);
    }
};

test "a fresh stored response answers a page's second request, and the page's process has nothing of it" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    // One message each way.
    const said = its.rig.browser_end.sent.load(.acquire);
    try its.expect(try its.request("/fresh"), "fresh", .local);
    try testing.expectEqual(1, its.rig.browser_end.sent.load(.acquire) - said);
    try testing.expectEqual(1, its.server.count());
    try testing.expectEqual(1, its.rig.browser.http_cache.?.entryCount());
    try testing.expectEqual(null, its.rig.page.http_cache);
    // Below another site at the top there is none; nor for a request without credentials.
    const elsewhere = try its.request("/fresh");
    allocator.free(elsewhere.network_partition_key.?);
    elsewhere.network_partition_key = try allocator.dupe(u8, "http://b.test");
    try its.expect(elsewhere, "fresh", .empty);
    const anonymous = try its.request("/fresh");
    anonymous.credentials_mode = .omit;
    try its.expect(anonymous, "fresh", .empty);
    try testing.expectEqual(3, its.server.count());
    // What may not be stored is not.
    for (0..2) |_| try its.expect(try its.request("/none"), "none", .empty);
    try testing.expectEqual(5, its.server.count());
    // And one that asks for no stored response gets none.
    const anew = try its.request("/fresh");
    anew.cache_mode = .reload;
    try its.expect(anew, "fresh", .empty);
    try testing.expectEqual(6, its.server.count());
}

test "a stored response that has to be checked is, with what the browser's process kept of it" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/checked"), "checked", .empty);
    const response = try its.fetchWith(try its.request("/checked"));
    defer response.deinit();
    try testing.expectEqual(2, its.server.count());
    try testing.expect(its.server.saw("If-None-Match: \"v1\""));
    try testing.expectEqual(200, response.status);
    try testing.expectEqual(.validated, response.cache_state);
    try testing.expectEqualStrings("checked", response.body.?.getBytes());
    // The stored one's header list, updated by the 304's, whose cookie is kept.
    try testing.expectEqualStrings("second", response.header_list.getFirstValue("X-Is").?);
    try testing.expectEqualStrings("no-cache", response.header_list.getFirstValue("Cache-Control").?);
    try testing.expect(!response.header_list.contains("Set-Cookie"));
    try testing.expectEqual(1, its.rig.jar.count());
}

test "a stored body that is longer than may be under way arrives whole" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    for ([_]fetch.internal.response.CacheState{ .empty, .local }) |state| {
        const response = try its.fetchWith(try its.request("/big"));
        defer response.deinit();
        try testing.expectEqual(state, response.cache_state);
        const body = response.body.?.getBytes();
        try testing.expectEqual(big.len * big_times, body.len);
        var at: usize = 0;
        while (at < body.len) : (at += big.len) try testing.expect(std.mem.eql(u8, &big, body[at..][0..big.len]));
    }
    try testing.expectEqual(1, its.server.count());
}

test "only-if-cached asks no server" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const before = try its.request("/fresh");
    before.cache_mode = .only_if_cached;
    const failed = try its.fetchWith(before);
    defer failed.deinit();
    try testing.expectEqual(.@"error", failed.response_type);
    try testing.expectEqual(0, its.server.count());
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    const after = try its.request("/fresh");
    after.cache_mode = .only_if_cached;
    try its.expect(after, "fresh", .local);
    try testing.expectEqual(1, its.server.count());
}

test "a request that may change what is stored makes it go" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    const post = try its.request("/fresh");
    try post.setMethod("POST");
    try its.expect(post, "fresh", .empty);
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    try testing.expectEqual(3, its.server.count());
}

test "a response that varies by the cookies is stored for those that the browser's process sent" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/vary"), "vary", .empty);
    try its.expect(try its.request("/vary"), "vary", .local);
    // (It sets one.)
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    try its.expect(try its.request("/vary"), "vary", .empty);
    try testing.expect(its.server.saw("Cookie: once=1"));
    try its.expect(try its.request("/vary"), "vary", .local);
    try testing.expectEqual(3, its.server.count());
}

test "a response that its page may not have is not stored either" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    // Another site's, by a request that may not read it: opaque-response blocking, which says so of these at the head, at the head, and at the body's end.
    for ([_][]const u8{ "/html", "/script", "/text" }, [_]bool{ false, true, true }) |path, is_kept| {
        const before = its.server.count();
        for (0..2) |_| {
            const asked = try its.request(path);
            asked.mode = .no_cors;
            asked.destination = .script;
            const response = try its.fetchWith(asked);
            defer response.deinit();
            try testing.expectEqual(!is_kept, response.response_type == .@"error");
        }
        try testing.expectEqual(@as(u32, if (is_kept) 1 else 2), its.server.count() - before);
    }
    try testing.expectEqual(2, its.rig.browser.http_cache.?.entryCount());
}

test "requests of one key wait for the response that the first of them brings, whichever page's they are" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    server.is_storable = true;
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: network.NetworkScheduler = .init(allocator);
    defer scheduler.deinit();
    var url_buf: [128]u8 = undefined;
    const asked: network.NetworkRequest = .{
        .url = try server.url(&url_buf, "/parts"),
        .method = "GET",
        .headers = &.{},
        .body = null,
        .cache = .{ .partition = "http://a.test", .mode = .default, .credentialed = true, .may_wait = true, .hold = false },
    };
    var heard: [3]Heard = @splat(.{});
    defer for (&heard) |*one| one.deinit();
    for (heard[0..2]) |*one| _ = try scheduler.startStreaming(allocator, &asked, &rig.route(), one.client());
    const job = try scheduler.startStreaming(allocator, &asked, &rig.route(), heard[2].client());
    const deadline = give_up.Deadline.default();
    // The first is with the server, and the others with the relay.
    server.sendPart();
    while (heard[0].status == 0) {
        try deadline.check("the first one's head");
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
    try testing.expectEqual(3, rig.relay.inFlight());
    try testing.expectEqual(0, heard[1].status);
    // One that goes leaves the others alone.
    scheduler.cancel(job);
    server.sendPart();
    server.sendPart();
    while (!heard[0].ended or !heard[1].ended or rig.relay.inFlight() != 0) {
        try deadline.check("both ends");
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
    for (heard[0..2]) |*one| {
        try testing.expectEqual(null, one.err);
        try testing.expect(one.in_order);
        try testing.expectEqualStrings("first second", one.body.items);
    }
    try testing.expectEqual(0, heard[2].status);
    try testing.expectEqual(1, heard[0].requests_sent);
    try testing.expectEqual(0, heard[1].requests_sent);
}

test "requests that waited for one response are answered together, in one write" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    server.is_storable = true;
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: network.NetworkScheduler = .init(allocator);
    defer scheduler.deinit();
    var url_buf: [128]u8 = undefined;
    const asked: network.NetworkRequest = .{
        .url = try server.url(&url_buf, "/parts"),
        .method = "GET",
        .headers = &.{},
        .body = null,
        .cache = .{ .partition = "http://a.test", .mode = .default, .credentialed = true, .may_wait = true, .hold = false },
    };
    var heard: [50]Heard = @splat(.{});
    defer for (&heard) |*one| one.deinit();
    for (&heard) |*one| _ = try scheduler.startStreaming(allocator, &asked, &rig.route(), one.client());
    const deadline = give_up.Deadline.default();
    server.sendPart();
    while (heard[0].status == 0) {
        try deadline.check("the first one's head");
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
    // (The last of them has been heard of: the relay looks at the requests in their order.)
    while (rig.relay.inFlight() != heard.len) {
        try deadline.check("the others to wait");
        clock.sleep(std.time.ns_per_ms / 2);
    }
    const said = rig.browser_end.sent.load(.acquire);
    const writes = rig.browser_end.writes.load(.acquire);
    server.sendPart();
    server.sendPart();
    for (&heard) |*one| {
        while (!one.ended) {
            try deadline.check("every end");
            _ = scheduler.pump();
            clock.sleep(std.time.ns_per_ms / 2);
        }
        try testing.expectEqual(null, one.err);
        try testing.expectEqualStrings("first second", one.body.items);
    }
    try testing.expect(rig.browser_end.sent.load(.acquire) - said >= heard.len);
    // The first one's body, in two parts at most, and all the others.
    try testing.expect(rig.browser_end.writes.load(.acquire) - writes <= 4);
}

test "a page's process that goes while its requests wait and a stored body is on its way leaves nothing behind" {
    if (comptime !@import("ipc").built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    server.is_storable = true;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    (try its.fetchWith(try its.request("/big"))).deinit();
    var scheduler: network.NetworkScheduler = .init(allocator);
    defer scheduler.deinit();
    const ask: network.NetworkRequest.CacheAsk = .{ .partition = "http://a.test", .mode = .default, .credentialed = true, .may_wait = true, .hold = true };
    var url_buf: [2][128]u8 = undefined;
    var asked: network.NetworkRequest = .{ .url = try server.url(&url_buf[0], "/parts"), .method = "GET", .headers = &.{}, .body = null, .cache = ask };
    var heard: [3]Heard = @splat(.{});
    defer for (&heard) |*one| one.deinit();
    for (heard[0..2]) |*one| _ = try scheduler.startStreaming(allocator, &asked, &its.rig.route(), one.client());
    server.sendPart();
    asked.url = try its.server.url(&url_buf[1], "", "/big");
    // (Of which nothing is read, so that it stays on its way.)
    const unread = try scheduler.startStreaming(allocator, &asked, &its.rig.route(), heard[2].client());
    scheduler.pause(unread);
    const deadline = give_up.Deadline.default();
    while (heard[0].status == 0 or its.rig.relay.inFlight() != 3) {
        try deadline.check("the first head and all three on their way");
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
    its.rig.endPage();
    try testing.expectEqual(0, its.rig.relay.inFlight());
    scheduler.unpause(unread);
    while (!heard[0].ended or !heard[1].ended or !heard[2].ended) {
        try deadline.check("the three ends");
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
    // (It had not said that the first may be stored.)
    try testing.expectEqual(1, its.rig.browser.http_cache.?.entryCount());
}
