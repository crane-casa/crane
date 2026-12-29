//! What a DevTools client has set for a page's requests, in the opening
//! handshake of its WebSockets (GitHub #1706): the headers of
//! Network.setExtraHTTPHeaders, and the user agent and the languages of
//! Emulation.setUserAgentOverride - Playwright's `extraHTTPHeaders`,
//! `userAgent` and `locale`. A server that asks for a token on its socket
//! hears it, and one user agent from one page.
//!
//! The handshake has all of it, each header in the place of the browser's own
//! of that name, as the page's other requests have: Host, Origin and Cookie
//! too ([ruling cmds1-48]). One answer for a page, a fetch() and a socket is
//! worth more here than any browser's list. Firefox 162 and WebKit 27.2 send
//! nearly all; Chrome 160 leaves out Origin and Referer, and with a Host or a
//! `Proxy-` header it loads no page at all (wpt-results/lanes/cmds1/evidence/
//! websocket/forbidden-all.txt, forbidden2-all.txt).
//!
//! What the handshake is made of stays its own (`isHandshakes`), and the
//! page's console names what was left out (src/webidl/impls/WebSocket.zig
//! `sayLeftOut`). Two more go the way they go for every request: the four of
//! Fetch Metadata are the browser's to say, and Proxy-Authorization is for a
//! proxy and never for a site (RFC 9110 11.7.2; curl_backend.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch");
const http_fetch = fetch.algorithms.http_fetch;

pub const Header = http_fetch.ExtraHeader;

/// Empty: no client said anything. Everything OWNED, by the allocator that
/// `of` was given.
pub const ClientHeaders = struct {
    user_agent: ?[]const u8 = null,
    accept_language: ?[]const u8 = null,
    /// Every other one, in the order in which the client gave them.
    others: std.ArrayListUnmanaged(Header) = .empty,

    /// What `said`, the override of the handshake's request, gives it.
    pub fn of(allocator: Allocator, said: http_fetch.UserAgentOverride) Allocator.Error!ClientHeaders {
        var self: ClientHeaders = .{};
        errdefer self.deinit(allocator);
        if (said.user_agent) |text| self.user_agent = try allocator.dupe(u8, text);
        if (said.accept_language orelse said.handshake_accept_language) |languages| self.accept_language = try fetch.algorithms.fetch_job.defaultAcceptLanguage(allocator, languages);
        for (said.handshake_extra_headers) |header| try self.set(allocator, header);
        for (said.extra_headers) |header| try self.set(allocator, header);
        return self;
    }

    /// One of the browser's own that the handshake has no place for: a client's of that name stands.
    pub fn addOwn(self: *ClientHeaders, allocator: Allocator, header: Header) Allocator.Error!void {
        for (self.others.items) |other| if (std.ascii.eqlIgnoreCase(other.name, header.name)) return;
        try self.set(allocator, header);
    }

    pub fn deinit(self: *ClientHeaders, allocator: Allocator) void {
        if (self.user_agent) |text| allocator.free(text);
        if (self.accept_language) |text| allocator.free(text);
        for (self.others.items) |header| {
            allocator.free(header.name);
            allocator.free(header.value);
        }
        self.others.deinit(allocator);
        self.* = .{};
    }

    fn set(self: *ClientHeaders, allocator: Allocator, header: Header) Allocator.Error!void {
        if (isHandshakes(header.name) or fetch.algorithms.fetch_metadata.isHeader(header.name) or std.ascii.eqlIgnoreCase(header.name, "Proxy-Authorization")) return;
        if (std.ascii.eqlIgnoreCase(header.name, "User-Agent")) return replace(allocator, &self.user_agent, header.value);
        if (std.ascii.eqlIgnoreCase(header.name, "Accept-Language")) return replace(allocator, &self.accept_language, header.value);
        const value = try allocator.dupe(u8, header.value);
        errdefer allocator.free(value);
        for (self.others.items) |*other| if (std.ascii.eqlIgnoreCase(other.name, header.name)) {
            allocator.free(other.value);
            other.value = value;
            return;
        };
        const name = try allocator.dupe(u8, header.name);
        errdefer allocator.free(name);
        try self.others.append(allocator, .{ .name = name, .value = value });
    }

    fn replace(allocator: Allocator, slot: *?[]const u8, value: []const u8) Allocator.Error!void {
        const copy = try allocator.dupe(u8, value);
        if (slot.*) |old| allocator.free(old);
        slot.* = copy;
    }
};

/// Whether the opening handshake is made of `name` (RFC 6455 4.1): with another
/// Connection or Upgrade it is none, the server's answer is checked by its
/// Sec-WebSocket-*, and with a Content-Length or a Transfer-Encoding the server
/// takes the first frames for a body.
pub fn isHandshakes(name: []const u8) bool {
    for ([_][]const u8{ "Connection", "Upgrade", "Content-Length", "Transfer-Encoding" }) |own| if (std.ascii.eqlIgnoreCase(name, own)) return true;
    return std.ascii.startsWithIgnoreCase(name, "Sec-WebSocket-");
}

test "a client's headers are its last ones, without those that the handshake is made of" {
    const allocator = std.testing.allocator;
    var said: ClientHeaders = try .of(allocator, .{
        .user_agent = "Agent/1",
        .handshake_accept_language = "pt-BR,pt",
        .handshake_extra_headers = &.{ .{ .name = "X-Test", .value = "tab" }, .{ .name = "X-Tab", .value = "1" } },
        .extra_headers = &.{
            .{ .name = "x-test", .value = "worker" },
            .{ .name = "Host", .value = "other.test" },
            .{ .name = "connection", .value = "close" },
            .{ .name = "Upgrade", .value = "h2c" },
            .{ .name = "Content-Length", .value = "3" },
            .{ .name = "Transfer-Encoding", .value = "chunked" },
            .{ .name = "sec-websocket-protocol", .value = "chat" },
            .{ .name = "user-agent", .value = "Extra/1" },
            .{ .name = "Cookie", .value = "a=1" },
        },
    });
    defer said.deinit(allocator);
    try std.testing.expectEqualStrings("Extra/1", said.user_agent.?);
    try std.testing.expectEqualStrings("pt-BR,pt;q=0.9", said.accept_language.?);
    const expected = [_]Header{ .{ .name = "X-Test", .value = "worker" }, .{ .name = "X-Tab", .value = "1" }, .{ .name = "Host", .value = "other.test" }, .{ .name = "Cookie", .value = "a=1" } };
    try std.testing.expectEqualDeep(&expected, said.others.items);
}

test "a failed allocation leaves nothing of a client's headers" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: Allocator) !void {
            var said: ClientHeaders = try .of(allocator, .{ .user_agent = "Agent/1", .accept_language = "de", .extra_headers = &.{ .{ .name = "A", .value = "1" }, .{ .name = "a", .value = "2" }, .{ .name = "User-Agent", .value = "x" } } });
            said.deinit(allocator);
        }
    }.run, .{});
}
