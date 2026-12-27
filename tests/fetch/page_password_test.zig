//! The passwords that the browser remembers - for a server's realm, and for the proxy - are kept in the browser's process, which adds them to what a page's asks for (src/fetch/
//! network/relay_passwords.zig; GitHub #691). The page's process has the one that it was given itself, and no other. In one process: xh_auth_retry_test.zig.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const network = fetch.network;
const InternalRequest = fetch.internal.InternalRequest;
const Rig = @import("page_network_rig").Rig;
const Server = @import("page_server.zig").Server;

const allocator = testing.allocator;

const right = "Authorization: Basic dXNlcjpwYXNz"; // user:pass

fn answerTo(asked: *const Server.Asked) Server.Answer {
    // (As a proxy it is asked for a whole URL.)
    if (std.mem.startsWith(u8, asked.target(), "http://")) return if (asked.has("Proxy-Authorization: Basic cHJveHk6cGFzcw==")) .{ .body = "through" } else .{ .status = "407 Proxy Authentication Required", .fields = "Proxy-Authenticate: Basic realm=\"p\"\r\n" };
    if (asked.of("/cors") or asked.of("/broken")) {
        const allows = "Access-Control-Allow-Origin: http://a.test\r\nAccess-Control-Allow-Methods: PUT\r\nAccess-Control-Max-Age: 600\r\n";
        if (std.mem.startsWith(u8, asked.head, "OPTIONS ")) return .{ .status = "204 No Content", .fields = allows };
        return .{ .fields = if (asked.of("/cors")) allows else "", .body = "in" };
    }
    if (std.mem.startsWith(u8, asked.target(), "/private/") and !asked.has(right)) return .{ .status = "401 Unauthorized", .fields = "WWW-Authenticate: Basic realm=\"r\"\r\n" };
    return .{ .body = "in" };
}

const Fixture = struct {
    server: Server,
    rig: Rig,

    fn init(self: *Fixture) !void {
        try self.initWith(.{});
    }

    fn initWith(self: *Fixture, options: network.NetworkContext.Options) !void {
        try self.server.start(answerTo);
        errdefer self.server.stop();
        try self.rig.init(options);
    }

    fn deinit(self: *Fixture) void {
        self.rig.deinit();
        self.server.stop();
    }

    /// The status that a page's request ends with.
    fn status(self: *Fixture, userinfo: []const u8, path: []const u8) !u16 {
        var url_buf: [96]u8 = undefined;
        const asked = try InternalRequest.init(allocator, try self.server.url(&url_buf, userinfo, path));
        defer asked.deinit();
        try asked.setOrigin("http://a.test");
        asked.network = &self.rig.page;
        asked.credentials_mode = .include;
        asked.network_partition_key = try allocator.dupe(u8, "http://a.test");
        asked.mode = .navigate;
        asked.use_url_credentials = true;
        var window: u8 = 0;
        asked.traversable_for_user_prompts = .{ .traversable = .{ .tab = 1, .window = &window } };
        var result = try fetch.algorithms.fetch(allocator, asked, .{});
        defer result.timing_info.deinit();
        defer result.response.deinit();
        return result.response.status;
    }
};

test "a password that a page's request was sent with is remembered in the browser's process, for whoever asks next" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try testing.expectEqual(401, try its.status("", "/private/a"));
    try testing.expectEqual(1, its.server.count());
    // Asked for, and sent once more with what the URL has.
    try testing.expectEqual(200, try its.status("user:pass@", "/private/a"));
    try testing.expectEqual(3, its.server.count());
    try testing.expect(its.rig.page.auth_entries.isEmpty());
    try testing.expect(!its.rig.browser.auth_entries.isEmpty());
    // The next one has it at once, below the same path.
    try testing.expectEqual(200, try its.status("", "/private/b"));
    try testing.expectEqual(4, its.server.count());
    try testing.expectEqual(200, try its.status("", "/public"));
    try testing.expect(!its.server.saw(right));
}

test "a password that the server refuses is remembered no longer" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try testing.expectEqual(401, try its.status("user:wrong@", "/private/a"));
    try testing.expectEqual(2, its.server.count());
    try testing.expect(its.server.saw("Authorization: Basic dXNlcjp3cm9uZw=="));
    try testing.expect(its.rig.browser.auth_entries.isEmpty());
    try testing.expect(its.rig.page.auth_entries.isEmpty());
    try testing.expectEqual(401, try its.status("", "/private/a"));
    try testing.expectEqual(3, its.server.count());
    try testing.expect(!its.server.saw("Authorization: Basic dXNlcjp3cm9uZw=="));
}

/// Whether a PUT of a page of a.test to `path` was let through.
fn putFrom(its: *Fixture, path: []const u8) !bool {
    var url_buf: [96]u8 = undefined;
    const asked = try InternalRequest.init(allocator, try its.server.url(&url_buf, "", path));
    defer asked.deinit();
    try asked.setOrigin("http://a.test");
    try asked.setMethod("PUT");
    asked.network = &its.rig.page;
    asked.network_partition_key = try allocator.dupe(u8, "http://a.test");
    asked.mode = .cors;
    asked.unsafe_request = true;
    var result = try fetch.algorithms.fetch(allocator, asked, .{});
    defer result.timing_info.deinit();
    defer result.response.deinit();
    return result.response.response_type != .@"error";
}

test "what a preflight allowed is remembered in the browser's process, until the request that it was for fails" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try testing.expect(try putFrom(&its, "/cors"));
    try testing.expectEqual(2, its.server.count());
    try testing.expectEqual(0, its.rig.page.preflight_cache.count());
    try testing.expectEqual(1, its.rig.browser.preflight_cache.count());
    try testing.expect(try putFrom(&its, "/cors"));
    try testing.expectEqual(3, its.server.count());
    // Its answer is not for a.test, whatever the preflight said.
    for (0..2) |_| try testing.expect(!try putFrom(&its, "/broken"));
    try testing.expectEqual(7, its.server.count());
    // (The page's process has said so and does not wait: the next request is behind it.)
    const deadline = give_up.Deadline.default();
    while (its.rig.browser.preflight_cache.count() != 1) {
        try deadline.check("the preflight to be forgotten");
        clock.sleep(std.time.ns_per_ms / 2);
    }
}

test "the proxy's password goes with every request once a page was given it, and is forgotten when the proxy refuses it" {
    var its: Fixture = undefined;
    try its.server.start(answerTo);
    defer its.server.stop();
    var proxy_buf: [64]u8 = undefined;
    try its.rig.init(.{ .proxy = .{ .manual = .{ .http = try its.server.url(&proxy_buf, "", "") } } });
    defer its.rig.deinit();
    const Case = struct { given: ?[]const u8, status: u16 };
    for ([_]Case{ .{ .given = null, .status = 407 }, .{ .given = "Basic cHJveHk6cGFzcw==", .status = 200 }, .{ .given = null, .status = 200 }, .{ .given = "Basic cHJveHk6d3Jvbmc=", .status = 407 }, .{ .given = null, .status = 407 } }) |case| {
        const asked: network.NetworkRequest = .{
            .url = "http://a.test/",
            .method = "GET",
            .headers = if (case.given) |value| &.{.{ .name = "Proxy-Authorization", .value = value }} else &.{},
            .body = null,
            .proxy_password_given = case.given != null,
        };
        var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
        var response = try its.rig.channel.sendAndWait(&asked, null, &ended);
        defer response.deinit();
        try testing.expectEqual(case.status, response.status);
        try testing.expect(ended.by_proxy);
    }
    try testing.expect(its.rig.browser.auth_entries.isEmpty());
}
