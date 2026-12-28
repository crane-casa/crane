//! IP address spaces (Local Network Access 2.1): whether an address is this machine's own, one of the network that it is on, or everybody's. What
//! a page of the public web may ask of the first two is `Reach`'s: a router, a printer and a developer's database answer whoever is inside.
//!
//! The address that counts is the one a connection is made to, whatever the name said (5.2 "DNS rebinding"), so the network asks: before it
//! opens a socket to an address, and before a request goes out on a connection, which the pool may have had (curl_backend.zig `mayConnect`,
//! `beforeEachRequest`; kit/curl's WebSocket the same). Who may reach what is decided before, on the agent's thread (request_client.zig).
//!
//! Spec: https://wicg.github.io/local-network-access/
const std = @import("std");
const proxy_rules = @import("proxy_rules.zig");

/// The least public first.
pub const AddressSpace = enum(u2) {
    loopback,
    local,
    public,

    pub fn fromString(text: []const u8) ?AddressSpace {
        return std.meta.stringToEnum(AddressSpace, text);
    }
};

/// What an operator says of the addresses of a block, before the table does (2.1: "User Agents MAY allow certain IP address blocks' address
/// space to be overridden through administrator or user configuration"): an intranet on public addresses is local, a test's server is public.
pub const Override = struct {
    /// IPv4 as an IPv4-mapped address, and `prefix` with it.
    block: [16]u8,
    prefix: u8,
    port: ?u16 = null,
    space: AddressSpace,

    /// "127.0.0.1:8446=public", "[2001:db8::1]:80=local" or a block of any port, "203.0.113.0/24=local", as Chrome's
    /// --ip-address-space-overrides has them. Null for anything else.
    pub fn parse(text: []const u8) ?Override {
        const sign = std.mem.lastIndexOfScalar(u8, text, '=') orelse return null;
        const space = AddressSpace.fromString(std.mem.trim(u8, text[sign + 1 ..], " ")) orelse return null;
        const where = std.mem.trim(u8, text[0..sign], " ");
        if (std.mem.lastIndexOfScalar(u8, where, '/')) |slash| {
            const ip = proxy_rules.parseIp(proxy_rules.stripBrackets(where[0..slash])) orelse return null;
            const bits = std.fmt.parseUnsigned(u8, where[slash + 1 ..], 10) catch return null;
            const most: u8 = if (ip.is_v4) 32 else 128;
            if (bits > most) return null;
            return .{ .block = ip.bytes, .prefix = bits + (128 - most), .space = space };
        }
        const colon = std.mem.lastIndexOfScalar(u8, where, ':') orelse return null;
        const ip = proxy_rules.parseIp(proxy_rules.stripBrackets(where[0..colon])) orelse return null;
        return .{ .block = ip.bytes, .prefix = 128, .port = std.fmt.parseUnsigned(u16, where[colon + 1 ..], 10) catch return null, .space = space };
    }

    /// The overrides of a list, which has commas between them.
    pub fn each(list: []const u8) Each {
        return .{ .words = std.mem.tokenizeAny(u8, list, ", ") };
    }

    pub const Each = struct {
        words: std.mem.TokenIterator(u8, .any),

        pub fn next(self: *Each) error{InvalidAddressSpaceOverrides}!?Override {
            return parse(self.words.next() orelse return null) orelse error.InvalidAddressSpaceOverrides;
        }
    };

    /// Whether `list` is one.
    pub fn valid(list: []const u8) bool {
        var all = each(list);
        while (all.next() catch return false) |_| {}
        return true;
    }

    /// The overrides of `list`. OWNED.
    pub fn parseList(allocator: std.mem.Allocator, list: []const u8) error{ OutOfMemory, InvalidAddressSpaceOverrides }![]Override {
        var overrides: std.ArrayListUnmanaged(Override) = .empty;
        errdefer overrides.deinit(allocator);
        var all = each(list);
        while (try all.next()) |override| try overrides.append(allocator, override);
        return overrides.toOwnedSlice(allocator);
    }
};

/// "Non-public IP address blocks" (2.1), in its order: the first that has an address says its space.
const blocks = blocks: {
    @setEvalBranchQuota(20_000);
    const table = [_]struct { []const u8, AddressSpace }{
        .{ "127.0.0.0/8", .loopback },
        .{ "10.0.0.0/8", .local },
        .{ "100.64.0.0/10", .local },
        .{ "172.16.0.0/12", .local },
        .{ "192.168.0.0/16", .local },
        .{ "198.18.0.0/15", .loopback },
        .{ "169.254.0.0/16", .local },
        .{ "::1/128", .loopback },
        .{ "fc00::/7", .local },
        .{ "fe80::/10", .local },
        .{ "fec0::/10", .local },
        .{ "0.0.0.0/32", .loopback },
        .{ "0.0.0.0/8", .local },
        .{ "::/128", .loopback },
        .{ "2001:db8::/32", .local },
        .{ "3fff::/20", .local },
    };
    var list: [table.len]Override = undefined;
    for (table, &list) |row, *block| block.* = Override.parse(row[0] ++ "=" ++ @tagName(row[1])).?;
    break :blocks list;
};

/// "Determine the IP address space" (2.1) of `address`, as curl writes one, that a connection's port `port` is at. One that cannot be read is
/// nobody's: "public".
pub fn of(address: []const u8, port: u16, overrides: []const Override) AddressSpace {
    // Of a link-local address the interface does not matter.
    const text = address[0 .. std.mem.indexOfScalar(u8, address, '%') orelse address.len];
    // Step 1, an "IPv4-mapped Address": every IPv4 address is one here.
    const ip = proxy_rules.parseIp(text) orelse return .public;
    for (overrides) |override| {
        if (override.port) |own| if (own != port) continue;
        if (proxy_rules.prefixMatches(ip.bytes, override.block, override.prefix)) return override.space;
    }
    // Steps 2 and 3.
    for (blocks) |block| if (proxy_rules.prefixMatches(ip.bytes, block.block, block.prefix)) return block.space;
    return .public;
}

/// The space that a URL's host says itself, for a request whose address nobody knows yet: an IP address's, or "local" for a name of the local
/// network's own, `printer.local` (3.1.1 "fetch", RFC 6762). Null: only the connection will tell.
pub fn ofHost(host: []const u8, port: u16, overrides: []const Override) ?AddressSpace {
    const bare = std.mem.trimEnd(u8, host, ".");
    if (std.mem.endsWith(u8, bare, ".local")) return .local;
    const literal = proxy_rules.stripBrackets(host);
    return if (proxy_rules.parseIp(literal) == null) null else of(literal, port, overrides);
}

/// What a request may connect to: the answer to "Local Network Access check" (3.1.1) for each space that the connection can turn out to be in.
pub const Reach = packed struct(u8) {
    local: bool = true,
    loopback: bool = true,
    /// The space that the page said the request goes to (`targetAddressSpace`), or its URL does: "If the resolved remote IP address does not
    /// belong to the IP address space specified as the targetAddressSpace option value, then the request will fail" (2.5), or a page could have
    /// any insecure request exempt from mixed content's rules.
    named: Named = .none,
    _: u4 = 0,

    pub const Named = enum(u2) { none, local, loopback };

    /// A request that nothing holds back.
    pub const all: Reach = .{};
    /// The public web alone: that of a page that came from there and has neither permission.
    pub const public_alone: Reach = .{ .local = false, .loopback = false };

    pub fn has(self: Reach, space: AddressSpace) bool {
        switch (self.named) {
            .none => {},
            .local => if (space != .local) return false,
            .loopback => if (space != .loopback) return false,
        }
        return switch (space) {
            .public => true,
            .local => self.local,
            .loopback => self.loopback,
        };
    }
};

test "the table of the blocks that are not public" {
    const t = std.testing;
    for ([_]struct { []const u8, AddressSpace }{
        .{ "127.0.0.1", .loopback },       .{ "127.255.0.9", .loopback },  .{ "::1", .loopback },
        .{ "0.0.0.0", .loopback },         .{ "0.1.2.3", .local },         .{ "::", .loopback },
        .{ "10.1.2.3", .local },           .{ "11.1.2.3", .public },       .{ "100.63.255.255", .public },
        .{ "100.64.0.1", .local },         .{ "100.127.255.255", .local }, .{ "100.128.0.0", .public },
        .{ "172.15.0.1", .public },        .{ "172.31.255.255", .local },  .{ "172.32.0.1", .public },
        .{ "192.168.1.1", .local },        .{ "169.254.169.254", .local }, .{ "198.19.0.1", .loopback },
        .{ "198.20.0.1", .public },        .{ "8.8.8.8", .public },        .{ "fd00::1", .local },
        .{ "fe80::1%en0", .local },        .{ "fec0::1", .local },         .{ "2001:db8::1", .local },
        .{ "2606:4700::1", .public },      .{ "3fff:0fff::1", .local },    .{ "::ffff:127.0.0.1", .loopback },
        .{ "::ffff:192.168.0.1", .local }, .{ "::ffff:8.8.8.8", .public }, .{ "not an address", .public },
    }) |row| t.expectEqual(row[1], of(row[0], 80, &.{})) catch |err| {
        std.debug.print("{s}\n", .{row[0]});
        return err;
    };
}

test "an operator's word goes before the table" {
    const t = std.testing;
    const list = try Override.parseList(t.allocator, "127.0.0.1:8446=public, 127.0.0.1:8445=local,203.0.113.0/24=local,[2606:4700::]/32=loopback");
    defer t.allocator.free(list);
    try t.expectEqual(AddressSpace.public, of("127.0.0.1", 8446, list));
    try t.expectEqual(AddressSpace.local, of("::ffff:127.0.0.1", 8445, list));
    try t.expectEqual(AddressSpace.loopback, of("127.0.0.1", 80, list));
    try t.expectEqual(AddressSpace.local, of("203.0.113.7", 1, list));
    try t.expectEqual(AddressSpace.public, of("203.0.114.7", 1, list));
    try t.expectEqual(AddressSpace.loopback, of("2606:4700::9", 443, list));
    for ([_][]const u8{ "", "127.0.0.1", "127.0.0.1=local", "127.0.0.1:80=near", "10.0.0.0/33=local", "name:80=local", "127.0.0.1:x=local" }) |bad| {
        try t.expectEqual(bad.len == 0, Override.valid(bad));
        try t.expectEqual(@as(?Override, null), Override.parse(bad));
    }
}

test "one word of a list that is no override spoils the list" {
    try std.testing.expectError(error.InvalidAddressSpaceOverrides, Override.parseList(std.testing.allocator, "127.0.0.1:80=public,127.0.0.1:81=near"));
}

test "a host that says its own space" {
    const t = std.testing;
    try t.expectEqual(AddressSpace.local, ofHost("printer.local", 80, &.{}).?);
    try t.expectEqual(AddressSpace.local, ofHost("192.168.1.1", 80, &.{}).?);
    try t.expectEqual(AddressSpace.loopback, ofHost("[::1]", 80, &.{}).?);
    try t.expectEqual(AddressSpace.public, ofHost("8.8.8.8", 80, &.{}).?);
    try t.expectEqual(@as(?AddressSpace, null), ofHost("local", 80, &.{}));
    try t.expectEqual(@as(?AddressSpace, null), ofHost("notlocal", 80, &.{}));
    try t.expectEqual(@as(?AddressSpace, null), ofHost("example.com", 80, &.{}));
}

test "what a request may reach" {
    const t = std.testing;
    const Row = struct { Reach, [3]bool };
    for ([_]Row{
        .{ .all, .{ true, true, true } },
        .{ .public_alone, .{ false, false, true } },
        .{ .{ .loopback = false }, .{ false, true, true } },
        .{ .{ .named = .local }, .{ false, true, false } },
        .{ .{ .local = false, .named = .local }, .{ false, false, false } },
        .{ .{ .named = .loopback }, .{ true, false, false } },
    }) |row| for (std.enums.values(AddressSpace), row[1]) |space, want| try t.expectEqual(want, row[0].has(space));
}
