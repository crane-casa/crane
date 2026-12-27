//! The passwords that the browser remembers - for a server's realm, and for the proxy - are kept in the browser's process, which adds them to what a page's asks for (src/fetch/
//! network/relay_passwords.zig; GitHub #691). The page's process has the one that it was given itself, and no other. In one process: xh_auth_retry_test.zig.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const InternalRequest = fetch.internal.InternalRequest;
const Rig = @import("page_network_rig").Rig;
const Server = @import("page_server.zig").Server;

const allocator = testing.allocator;

const right = "Authorization: Basic dXNlcjpwYXNz"; // user:pass

fn answerTo(asked: *const Server.Asked) Server.Answer {
    if (std.mem.startsWith(u8, asked.target(), "/private/") and !asked.has(right)) return .{ .status = "401 Unauthorized", .fields = "WWW-Authenticate: Basic realm=\"r\"\r\n" };
    return .{ .body = "in" };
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
