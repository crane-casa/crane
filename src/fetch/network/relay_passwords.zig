//! The passwords that the browser remembers, for the requests of a page's process
//! (GitHub #691): Fetch's authentication entries, and the one that a proxy took
//! (auth_entries.zig), are the browser's process's, which adds them to a request where the
//! page's says that they belong (`NetworkRequest.password_ask`). The page's has the ones that
//! it was given itself - in an address, or by whoever it asked - and says for which realm; it
//! never sees one that another page was given.
//!
//! A password that is refused is forgotten here, as the answer comes: the page's process asks
//! for another one or not.
//!
//! Chrome: net::HttpAuthCache of the network service's session, and HttpAuthController in it
//! (net/http/http_auth_cache.h, http_auth_controller.cc), which a renderer cannot read.
//! Firefox: nsHttpAuthCache of the parent process's handler (netwerk/protocol/http/
//! nsHttpAuthCache.h, nsHttpChannelAuthProvider.cpp). WebKit: the networking process's
//! credential storage (Source/WebKit/NetworkProcess, WebCore::CredentialStorage).

const std = @import("std");
const Allocator = std.mem.Allocator;
const backend = @import("backend.zig");
const origins = @import("../internal/origins.zig");
const http_fetch = @import("../algorithms/http_fetch.zig");
const NetworkContext = @import("network_context.zig").NetworkContext;
const NetworkRequest = backend.NetworkRequest;
const Header = NetworkRequest.Header;

const server_header = "Authorization";
const proxy_header = "Proxy-Authorization";

/// What a request went out with, until its answer says whether it was taken. The arena's that
/// it was made in.
pub const Sent = struct {
    server: ?Server = null,
    /// The proxy's, of a request to `url`.
    proxy: ?Pair = null,
    url: []const u8 = "",

    const Pair = struct { username: []const u8, password: []const u8 };
    const Server = struct { partition: []const u8, origin: []const u8, realm: []const u8, its: Pair };

    /// The answer has `status`: one that was refused is remembered no longer.
    pub fn answered(self: *const Sent, context: *NetworkContext, status: u16) void {
        switch (status) {
            401 => if (self.server) |server| context.auth_entries.removeMatching(server.partition, server.origin, server.realm, server.its.username, server.its.password),
            407 => if (self.proxy) |pair| context.forgetProxyPassword(self.url, pair.username, pair.password),
            else => {},
        }
    }
};

/// Add to `headers`, those of `request`, the passwords that go with it, and remember the ones
/// that its page was given. `headers` has room for one more. What it goes with, which is
/// `arena`'s, as what is added is.
pub fn add(arena: Allocator, context: *NetworkContext, request: *const NetworkRequest, headers: *std.ArrayList(Header)) Allocator.Error!Sent {
    if (request.password_ask == null and !request.proxy_password_given and context.auth_entries.isEmpty()) return .{};
    var sent: Sent = .{ .url = try arena.dupe(u8, request.url) };

    if (request.password_ask) |ask| if (find(headers.items, server_header)) |at| {
        const partition = try arena.dupe(u8, ask.partition);
        const origin = try origins.serializedOriginOf(arena, request.url);
        const path = http_fetch.urlPath(request.url);
        if (ask.realm) |realm| {
            if (try pairOf(arena, headers.items[at].value)) |pair| {
                sent.server = .{ .partition = partition, .origin = origin, .realm = try arena.dupe(u8, realm), .its = pair };
                // (No memory for it: it is asked for again.)
                context.auth_entries.put(partition, origin, realm, path, pair.username, pair.password) catch {};
            }
        } else if (try context.auth_entries.lookup(arena, partition, origin, path)) |kept| {
            const pair: Sent.Pair = .{ .username = kept.username, .password = kept.password };
            sent.server = .{ .partition = partition, .origin = origin, .realm = kept.realm, .its = pair };
            headers.items[at].value = try http_fetch.basicValue(arena, pair.username, pair.password);
        } else _ = headers.orderedRemove(at);
    };

    if (find(headers.items, proxy_header)) |at| {
        if (request.proxy_password_given) if (try pairOf(arena, headers.items[at].value)) |pair| {
            sent.proxy = pair;
            context.keepProxyPassword(request.url, pair.username, pair.password);
        };
    } else try addProxys(&sent, arena, context, headers);
    return sent;
}

/// The request goes out again, by the next proxy, which has a password of its own or none:
/// `headers` for that, `arena`'s.
pub fn forNextProxy(sent: *Sent, arena: Allocator, context: *NetworkContext, headers: []const Header) Allocator.Error![]const Header {
    if (sent.proxy == null) return headers;
    var its: std.ArrayList(Header) = try .initCapacity(arena, headers.len);
    for (headers) |header| if (!std.ascii.eqlIgnoreCase(header.name, proxy_header)) its.appendAssumeCapacity(header);
    sent.proxy = null;
    try addProxys(sent, arena, context, &its);
    return its.items;
}

fn addProxys(sent: *Sent, arena: Allocator, context: *NetworkContext, headers: *std.ArrayList(Header)) Allocator.Error!void {
    const kept = (try context.proxyPassword(arena, sent.url)) orelse return;
    headers.appendAssumeCapacity(.{ .name = proxy_header, .value = try http_fetch.basicValue(arena, kept.username, kept.password) });
    sent.proxy = .{ .username = kept.username, .password = kept.password };
}

fn find(headers: []const Header, name: []const u8) ?usize {
    for (headers, 0..) |header, i| if (std.ascii.eqlIgnoreCase(header.name, name)) return i;
    return null;
}

/// The two in a `Basic` header's value (RFC 7617 2: no colon is in the first). Null: it is
/// none.
fn pairOf(arena: Allocator, value: []const u8) Allocator.Error!?Sent.Pair {
    const scheme = "Basic ";
    if (!std.ascii.startsWithIgnoreCase(value, scheme)) return null;
    const decoder = std.base64.standard.Decoder;
    const said = value[scheme.len..];
    const plain = try arena.alloc(u8, decoder.calcSizeForSlice(said) catch return null);
    decoder.decode(plain, said) catch return null;
    const colon = std.mem.indexOfScalar(u8, plain, ':') orelse return null;
    return .{ .username = plain[0..colon], .password = plain[colon + 1 ..] };
}

test "a header's two parts" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const value = try http_fetch.basicValue(arena.allocator(), "user", "pa:ss");
    const pair = (try pairOf(arena.allocator(), value)).?;
    try testing.expectEqualStrings("user", pair.username);
    try testing.expectEqualStrings("pa:ss", pair.password);
    for ([_][]const u8{ "", "Basic", "Basic !!", "Bearer dXNlcjpwYXNz", "Basic dXNlcg==" }) |bad| try testing.expectEqual(null, try pairOf(arena.allocator(), bad));
}
