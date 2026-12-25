//! What an origin's `Clear-Site-Data: "cache"` takes of a network context's caches (Clear Site Data 4.2.3; GitHub #1214): the answers of the
//! origin that are stored and those on their way, but the one that has the header; and of what CORS preflights permitted what the origin
//! permitted others and what it was permitted, one that was asked for before it too. tests/html/parse2_clear_cache_test.zig has a page of it.
const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const NetworkContext = fetch.network.NetworkContext;
const HttpCache = fetch.cache.HttpCache;
const StoredResponse = fetch.cache.StoredResponse;
const http_fetch = fetch.algorithms.http_fetch;

fn stored(partition: []const u8, url: []const u8) !*StoredResponse {
    return StoredResponse.create(testing.allocator, .{
        .partition = partition,
        .url = url,
        .status = 200,
        .status_message = "OK",
        .headers = &.{.{ .name = "Cache-Control", .value = "max-age=60" }},
        .body = "body",
        .request_time = 1000,
        .response_time = 1001,
    });
}

test "clearing an origin's cache dooms what is on its way for it, whoever asked, but the write of the request that it is told of (GitHub #1214)" {
    const cache = try HttpCache.create(testing.allocator, .{});
    defer cache.close();
    const Write = struct { partition: []const u8, url: []const u8, owner: usize, doomed: bool };
    const writes = [_]Write{
        .{ .partition = "p", .url = "https://a.test/x", .owner = 0x10, .doomed = true },
        // Two of one address: the older one has the header.
        .{ .partition = "p", .url = "https://a.test/two", .owner = 0x20, .doomed = false },
        .{ .partition = "p", .url = "https://a.test/two", .owner = 0x30, .doomed = true },
        // The same origin's below another site.
        .{ .partition = "q", .url = "https://a.test:443/x?y", .owner = 0x40, .doomed = true },
        // Other origins'.
        .{ .partition = "p", .url = "https://a.test:8443/x", .owner = 0x50, .doomed = false },
        .{ .partition = "p", .url = "http://a.test/x", .owner = 0x60, .doomed = false },
        .{ .partition = "p", .url = "https://www.a.test/x", .owner = 0x70, .doomed = false },
    };
    var records: [writes.len]@typeInfo(@TypeOf(cache.beginWrite("", "", true, 0))).optional.child = undefined;
    for (writes, &records) |write, *record| record.* = cache.beginWrite(write.partition, write.url, true, write.owner).?;
    cache.clearOrigin("https://a.test", 0x20);
    for (writes, records) |write, record| {
        errdefer std.debug.print("{s} below {s}\n", .{ write.url, write.partition });
        try testing.expectEqual(write.doomed, record.isDoomed());
        // Who waited for a doomed one looks again, and asks the network.
        try testing.expectEqual(write.doomed, record.isSettled());
        cache.publishWrite(try stored(write.partition, write.url), record);
        cache.endWrite(record);
    }
    try testing.expectEqual(@as(usize, 4), cache.entryCount());
    for (writes[1..2] ++ writes[4..]) |write| cache.lookup(write.partition, write.url, true).?.release();
    // Nobody's: a request that the browser itself made for the clearing.
    const last = cache.beginWrite("p", "https://a.test/last", true, 0x80).?;
    cache.clearOrigin("https://a.test", 0);
    try testing.expect(last.isDoomed());
    cache.endWrite(last);
    try testing.expectEqual(@as(usize, 3), cache.entryCount());
}

test "clearing an origin's cache forgets what it permitted, and what others permitted its pages (GitHub #1214)" {
    var network = NetworkContext.init(testing.allocator);
    defer network.deinit();
    const cache = &network.preflight_cache;
    const Permission = struct { partition: []const u8, origin: []const u8, url: []const u8, stays: bool };
    const permissions = [_]Permission{
        .{ .partition = "https://shop.test", .origin = "https://shop.test", .url = "https://api.test/one", .stays = false },
        .{ .partition = "https://top.test", .origin = "https://shop.test", .url = "https://api.test:443/two", .stays = false },
        .{ .partition = "https://top.test", .origin = "https://api.test", .url = "https://pay.test/", .stays = false },
        .{ .partition = "https://shop.test", .origin = "https://shop.test", .url = "https://api.test:8443/", .stays = true },
        .{ .partition = "https://api.test", .origin = "https://shop.test", .url = "https://pay.test/", .stays = true },
        .{ .partition = "https://shop.test", .origin = "null", .url = "http://api.test/", .stays = true },
    };
    for (permissions) |p| try cache.store(.{ .network_partition_key = p.partition, .origin = p.origin, .url = p.url }, 0, 600, &.{"PUT"}, &.{}, false);
    network.clearCachesOf("https://api.test", 0);
    for (permissions) |p| {
        errdefer std.debug.print("{s} of {s} below {s}\n", .{ p.url, p.origin, p.partition });
        try testing.expectEqual(p.stays, cache.allows(.{ .network_partition_key = p.partition, .origin = p.origin, .url = p.url }, 1, false, "PUT", &.{}));
    }
    try testing.expectEqual(@as(usize, 3), cache.count());
    network.clearCaches();
    try testing.expectEqual(@as(usize, 0), cache.count());
}

test "a preflight that was asked for before its origin's cache was cleared permits its request, and is not remembered (GitHub #1214)" {
    const allocator = testing.allocator;
    var network = NetworkContext.init(allocator);
    defer network.deinit();
    const request = try fetch.internal.InternalRequest.init(allocator, "https://api.test/data");
    defer request.deinit();
    request.network = &network;
    request.network_partition_key = try allocator.dupe(u8, "https://shop.test");
    try request.setOrigin("https://shop.test");
    request.mode = .cors;
    try request.header_list.append("X-One", "1");
    var headers = [_]fetch.NetworkResponse.Header{
        .{ .name = "Access-Control-Allow-Origin", .value = "*" },
        .{ .name = "Access-Control-Allow-Headers", .value = "x-one" },
        .{ .name = "Access-Control-Max-Age", .value = "600" },
    };
    const answer: fetch.NetworkResponse = .{ .allocator = allocator, .status = 200, .http_version = .http_1_1, .headers = &headers, .body = null, .final_url = null, .total_time_ms = 0, .time_to_first_byte_ms = 0, .redirect_count = 0, .remote_ip = null, .remote_port = null };
    for ([_]bool{ true, false }) |cleared| {
        try testing.expect(try http_fetch.corsPreflightNeeded(allocator, request));
        const preflight = try http_fetch.corsPreflightFetchStart(allocator, request);
        defer http_fetch.freeNetworkRequest(allocator, preflight);
        if (cleared) network.clearCachesOf("https://api.test", 0);
        try testing.expect(try http_fetch.corsPreflightFetchFinish(allocator, request, &answer));
        try testing.expectEqual(@as(usize, if (cleared) 0 else 1), network.preflight_cache.count());
    }
    try testing.expect(!try http_fetch.corsPreflightNeeded(allocator, request));
}
