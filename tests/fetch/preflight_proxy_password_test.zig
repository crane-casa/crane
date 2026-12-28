//! A CORS preflight goes by the proxy that its request goes by, which has asked for a password: it has the one that the proxy took (Fetch, HTTP-network-or-cache fetch step 8.22, which
//! CORS-preflight fetch step 6 runs as well).

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const FetchJob = fetch.algorithms.FetchJob;
const InternalRequest = fetch.internal.InternalRequest;
const NetworkContext = fetch.network.NetworkContext;

const allocator = testing.allocator;

test "a preflight goes out with its proxy's password" {
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{ .proxy = .{ .manual = .{ .http = "http://proxy.test:3128" } } });
    context.keepProxyPassword(NetworkContext.proxyName(context.proxyFor("http://api.test/"), "http://api.test/").?, "a", "1");
    const request = try InternalRequest.init(allocator, "http://api.test/");
    defer request.deinit();
    try request.setOrigin("http://shop.test");
    try request.setMethod("PUT");
    request.network = &context;
    request.network_partition_key = try allocator.dupe(u8, "http://shop.test");
    request.mode = .cors;
    request.unsafe_request = true;
    const job: *FetchJob = try .create(allocator, request, false, .{});
    defer job.destroy();
    try testing.expect(try job.start() == .network);
    try testing.expect(job.isPreflight());
    const sent: ?[]const u8 = for (job.pendingNetworkRequest().?.headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "Proxy-Authorization")) break header.value;
    } else null;
    try testing.expectEqualStrings("Basic YTox", sent orelse return error.NoPassword);
}
