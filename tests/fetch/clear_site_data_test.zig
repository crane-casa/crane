//! Clear Site Data (https://w3c.github.io/webappsec-clear-site-data/): the
//! `Clear-Site-Data` response header as fetch parses it (4.1) and what
//! "clear site data for response" (4.2) hands the request's Browser, and the
//! Fetch Integration step (3.2) in HTTP-network fetch.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const csd = fetch.algorithms.clear_site_data;
const HeaderList = fetch.HeaderList;
const CookieJar = fetch.internal.CookieJar;
const Types = csd.Types;

fn parse(values: []const []const u8) !Types {
    var headers = HeaderList.init(testing.allocator);
    defer headers.deinit();
    for (values) |value| try headers.append("Clear-Site-Data", value);
    return csd.parseHeader(&headers);
}

test "4.1: each type, with clientHints for cache and cookies, and the wildcard" {
    try testing.expectEqual(Types{ .storage = true }, try parse(&.{"\"storage\""}));
    try testing.expectEqual(Types{ .cache = true, .client_hints = true }, try parse(&.{"\"cache\""}));
    try testing.expectEqual(Types{ .cookies = true, .client_hints = true }, try parse(&.{"\"cookies\""}));
    try testing.expectEqual(Types{ .execution_contexts = true }, try parse(&.{"\"executionContexts\""}));
    try testing.expectEqual(Types{ .client_hints = true }, try parse(&.{"\"clientHints\""}));
    try testing.expectEqual(
        Types{ .cache = true, .cookies = true, .storage = true, .execution_contexts = true, .client_hints = true },
        try parse(&.{"\"*\""}),
    );
    try testing.expectEqual(Types{ .storage = true, .cookies = true, .client_hints = true }, try parse(&.{"\"storage\", \"cookies\""}));
}

test "4.1, as the browsers parse: OWS and empty elements are skipped, unknown and malformed entries ignored" {
    // Whitespace around an element, and empty elements (#rule).
    try testing.expectEqual(Types{ .storage = true }, try parse(&.{" \t\"storage\" ,, "}));
    // An unknown type is ignored (4.1: "User agents MUST ignore unknown
    // types"); so is a malformed entry beside a known one - Chrome, Firefox
    // and Safari match each comma-separated entry on its own.
    try testing.expectEqual(Types{ .storage = true }, try parse(&.{"\"foo\", storage, \"storage\""}));
    // Exact, case-sensitive, quoted.
    try testing.expectEqual(Types{}, try parse(&.{"\"Storage\""}));
    try testing.expectEqual(Types{}, try parse(&.{"storage"}));
    try testing.expectEqual(Types{}, try parse(&.{"\"storage"}));
    // More than one header line: their values combine.
    try testing.expectEqual(Types{ .storage = true, .cache = true, .client_hints = true }, try parse(&.{ "\"storage\"", "\"cache\"" }));
    // No header.
    try testing.expectEqual(Types{}, try parse(&.{}));
}

/// A Browser's clearer that records what it was asked.
const Recording = struct {
    calls: u32 = 0,
    origin: [64]u8 = undefined,
    origin_len: usize = 0,
    /// The partition: its site, and a frame of another site around or not.
    below: [64]u8 = undefined,
    below_len: usize = 0,
    types: Types = .{},

    fn clearer(self: *Recording) csd.Clearer {
        return .{ .context = self, .clear = clear };
    }

    fn clear(context: *anyopaque, site: csd.Site, types: Types) void {
        const self: *Recording = @ptrCast(@alignCast(context));
        self.calls += 1;
        @memcpy(self.origin[0..site.origin.len], site.origin);
        self.origin_len = site.origin.len;
        const text = if (site.partition) |partition| std.fmt.bufPrint(&self.below, "{s} {s}", .{ partition.top_level_site, if (partition.has_cross_site_ancestor) "across" else "own" }) else std.fmt.bufPrint(&self.below, "none", .{});
        self.below_len = (text catch unreachable).len;
        self.types = types;
    }

    fn belowSeen(self: *const Recording) []const u8 {
        return self.below[0..self.below_len];
    }

    fn originSeen(self: *const Recording) []const u8 {
        return self.origin[0..self.origin_len];
    }
};

fn clearFor(recording: *Recording, url: []const u8, value: []const u8) !void {
    var network = fetch.network.NetworkContext.init(testing.allocator);
    defer network.deinit();
    return clearBelow(&network, recording, url, value, null, false, null);
}

/// A response to a request of a page below `site`, with a frame of another site around it or not.
fn clearBelow(network: *fetch.network.NetworkContext, recording: *Recording, url: []const u8, value: []const u8, site: ?[]const u8, across: bool, jar: ?*CookieJar) !void {
    var headers = HeaderList.init(testing.allocator);
    defer headers.deinit();
    try headers.append("Clear-Site-Data", value);
    network.site_data = recording.clearer();
    const request = try fetch.internal.InternalRequest.init(testing.allocator, url);
    defer request.deinit();
    request.network = network;
    request.cookie_jar = jar;
    request.client_has_cross_site_ancestor = across;
    if (site) |top| request.network_partition_key = try testing.allocator.dupe(u8, top);
    try csd.clearSiteDataForResponse(testing.allocator, request, &headers);
}

test "4.2: the response URL's origin and the parsed types reach the Browser" {
    var recording: Recording = .{};
    try clearFor(&recording, "https://example.com:443/logout?x=1", "\"storage\"");
    try testing.expectEqual(@as(u32, 1), recording.calls);
    try testing.expectEqualStrings("https://example.com", recording.originSeen());
    try testing.expectEqual(Types{ .storage = true }, recording.types);
}

test "4.2 step 1: only an a priori authenticated URL clears; no recognized type clears nothing" {
    var recording: Recording = .{};
    // Not a priori authenticated: http on a public host.
    try clearFor(&recording, "http://example.com/logout", "\"storage\"");
    try testing.expectEqual(@as(u32, 0), recording.calls);
    // A potentially trustworthy origin is: localhost.
    try clearFor(&recording, "http://localhost:8000/logout", "\"storage\"");
    try testing.expectEqual(@as(u32, 1), recording.calls);
    try testing.expectEqualStrings("http://localhost:8000", recording.originSeen());
    // Nothing recognized: nothing to clear (Chrome: "No recognized types
    // specified").
    try clearFor(&recording, "https://example.com/", "\"unknown\"");
    try testing.expectEqual(@as(u32, 1), recording.calls);
}

test "4.2: what a response clears is its origin's below the site that fetched it (GitHub #1169)" {
    var network = fetch.network.NetworkContext.init(testing.allocator);
    defer network.deinit();
    var recording: Recording = .{};
    // A request that nobody's page made, a frame of the page's own site, one of another, and one below a frame of another.
    for ([_]struct { ?[]const u8, bool, []const u8 }{
        .{ null, false, "https://shop.test own" },
        .{ "https://shop.test", false, "https://shop.test own" },
        .{ "https://bank.test", false, "https://bank.test across" },
        .{ "https://shop.test", true, "https://shop.test across" },
        // Below an opaque origin nothing is kept.
        .{ "null", true, "none" },
    }) |row| {
        try clearBelow(&network, &recording, "https://www.shop.test/bye", "\"storage\"", row[0], row[1], null);
        try testing.expectEqualStrings("https://www.shop.test", recording.originSeen());
        try testing.expectEqualStrings(row[2], recording.belowSeen());
    }
}

test "4.2.4: the cookies of the registered domain go, and the passwords that were given there (GitHub #1169)" {
    const a = testing.allocator;
    var network = fetch.network.NetworkContext.init(a);
    defer network.deinit();
    var jar: CookieJar = .init(a);
    defer jar.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "https://www.shop.test/", "session=1; Secure; HttpOnly" },
        .{ "https://www.shop.test/", "wide=1; Domain=shop.test; Path=/deep" },
        .{ "https://pay.shop.test/", "other=1" },
        .{ "https://myshop.test/", "stays=1" },
        .{ "https://bank.test/", "stays=1" },
    }) |row| {
        const request = try fetch.internal.InternalRequest.init(a, row[0]);
        defer request.deinit();
        request.cookie_jar = &jar;
        var headers = HeaderList.init(a);
        defer headers.deinit();
        try headers.append("Set-Cookie", row[1]);
        try fetch.algorithms.cookies.storeResponseCookies(a, request, &headers);
    }
    const passwords = &network.auth_entries;
    const sites = [_][]const u8{ "https://www.shop.test", "https://pay.shop.test", "https://bank.test", "https://myshop.test" };
    for (sites) |origin| for ([_][]const u8{ "https://shop.test", "https://bank.test" }) |top| {
        try passwords.put(top, origin, "one", "/", "user", "pass");
        try passwords.put(top, origin, "two", "/two/", "user", "pass");
    };
    var recording: Recording = .{};
    // "storage" takes none of them.
    try clearBelow(&network, &recording, "https://www.shop.test/bye", "\"storage\"", "https://shop.test", false, &jar);
    try testing.expectEqual(5, jar.count());
    try testing.expectEqual(16, passwords.entry_count.load(.monotonic));
    try clearBelow(&network, &recording, "https://www.shop.test/bye", "\"cookies\"", "https://shop.test", false, &jar);
    try testing.expectEqual(2, jar.count());
    for (jar.cookies.items) |cookie| try testing.expectEqualStrings("stays", cookie.name);
    // Those below the page's own site: the site has given others below somebody else's.
    try testing.expectEqual(12, passwords.entry_count.load(.monotonic));
    for (sites, [_]bool{ false, false, true, true }) |origin, stays| {
        var own = try passwords.lookup(a, "https://shop.test", origin, "/two/");
        defer if (own) |*found| found.deinit(a);
        try testing.expectEqual(stays, own != null);
        var elsewhere = try passwords.lookup(a, "https://bank.test", origin, "/two/");
        defer if (elsewhere) |*found| found.deinit(a);
        try testing.expect(elsewhere != null);
    }
}

fn networkAnswer(headers: []fetch.NetworkResponse.Header) fetch.NetworkResponse {
    return .{
        .allocator = testing.allocator,
        .status = 200,
        .http_version = .http_1_1,
        .headers = headers,
        .body = null,
        .final_url = null,
        .total_time_ms = 0,
        .time_to_first_byte_ms = 0,
        .redirect_count = 0,
        .remote_ip = null,
        .remote_port = null,
    };
}

test "3.2: HTTP-network fetch clears for a response with the header when includeCredentials is true" {
    const allocator = testing.allocator;
    var network = fetch.network.NetworkContext.init(allocator);
    defer network.deinit();
    var recording: Recording = .{};
    network.site_data = recording.clearer();

    const request = try fetch.internal.InternalRequest.init(allocator, "https://example.com/clear");
    defer request.deinit();
    request.network = &network;
    const controller = try fetch.internal.FetchController.init(allocator);
    defer controller.deinit();
    var timing = fetch.internal.FetchTimingInfo.init(allocator);
    defer timing.deinit();
    const params = try fetch.internal.FetchParams.init(allocator, request, controller, &timing);
    defer params.deinit();

    var headers = [_]fetch.NetworkResponse.Header{.{ .name = "Clear-Site-Data", .value = "\"storage\"" }};
    const answer = networkAnswer(&headers);

    // The credentials flag unset: the header is not acted on (3.2 step 15,
    // "If credentials flag is set").
    request.credentials_mode = .omit;
    const ignored = try fetch.algorithms.http_fetch.httpNetworkFetchFinish(allocator, params, &answer, 0, null);
    ignored.deinit();
    try testing.expectEqual(@as(u32, 0), recording.calls);

    request.credentials_mode = .same_origin;
    const cleared = try fetch.algorithms.http_fetch.httpNetworkFetchFinish(allocator, params, &answer, 0, null);
    cleared.deinit();
    try testing.expectEqual(@as(u32, 1), recording.calls);
    try testing.expectEqualStrings("https://example.com", recording.originSeen());
    try testing.expectEqual(Types{ .storage = true }, recording.types);
}
