//! Which address a host of a URL is connected to, by an operator's list
//! (GitHub #1564): `--host-resolver-rules`, "MAP *.test 127.0.0.1", for a
//! test's server or a recorded site that plays a public one. The URL, its
//! origin, the `Host` header and the name that the server's certificate has to
//! have stay the site's; only the connection goes elsewhere.
//!
//! Reproduced from Chromium (net/base/host_mapping_rules.cc and
//! net/dns/mapped_host_resolver.cc at 5a8465c2f0d8, BSD-3-Clause,
//! THIRD_PARTY_NOTICES.md; no code copied): the grammar, and that the first
//! MAP that fits counts, unless an EXCLUDE fits the host. Firefox and Safari
//! have no such list (Firefox's preference network.dns.localDomains sends
//! names to this machine).
//!
//! A request that a proxy carries is the proxy's to connect.

const std = @import("std");
const Allocator = std.mem.Allocator;
const proxy_rules = @import("proxy_rules.zig");
const ConnectTo = @import("kit_curl_share").options.ConnectTo;

pub const HostRules = struct {
    arena: std.heap.ArenaAllocator,
    /// The list as it was given.
    text: []const u8 = "",
    maps: []const Map = &.{},
    excluded: []const []const u8 = &.{},

    const Map = struct {
        /// Lowercase: of a host, or of a host and a port.
        pattern: []const u8,
        /// Its place never changes: transfers borrow it.
        to: *const ConnectTo,
    };

    /// The rules of `text`. What is none is left out, as Chrome leaves it (`unread`).
    pub fn parse(allocator: Allocator, text: []const u8) Allocator.Error!HostRules {
        var self: HostRules = .{ .arena = .init(allocator) };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        self.text = try arena.dupe(u8, text);
        var maps: std.ArrayList(Map) = .empty;
        var excluded: std.ArrayList([]const u8) = .empty;
        var rules = std.mem.splitScalar(u8, self.text, ',');
        while (rules.next()) |rule| {
            const read = (Read.of(rule) catch continue) orelse continue;
            const pattern = try std.ascii.allocLowerString(arena, read.pattern);
            const place = read.place orelse {
                try excluded.append(arena, pattern);
                continue;
            };
            const to = try arena.create(ConnectTo);
            to.* = .{ .where = try place.where(arena) };
            try maps.append(arena, .{ .pattern = pattern, .to = to });
        }
        self.maps = maps.items;
        self.excluded = excluded.items;
        return self;
    }

    pub fn deinit(self: *HostRules) void {
        self.arena.deinit();
    }

    /// What of `text` is no rule, one after the other, for who has to say so. Playwright 1.66.1 passes quotation marks
    /// inside the value (`--host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE localhost"`, with no shell to take them
    /// off), so that neither of its two says what it means, in Chrome neither.
    pub fn unread(text: []const u8) Unread {
        return .{ .rules = std.mem.splitScalar(u8, text, ',') };
    }

    pub const Unread = struct {
        rules: std.mem.SplitIterator(u8, .scalar),

        pub fn next(self: *Unread) ?[]const u8 {
            while (self.rules.next()) |rule| _ = Read.of(rule) catch return std.mem.trim(u8, rule, " \t\r\n");
            return null;
        }
    };

    /// Where a connection for `url` goes, BORROWED; null: to the URL's own host.
    pub fn connectTo(self: *const HostRules, url: []const u8) ?*const ConnectTo {
        if (self.maps.len == 0) return null;
        const target = proxy_rules.Target.of(url) orelse return null;
        var room: [max_text]u8 = undefined;
        const open, const close = if (isIpv6(target.host)) .{ "[", "]" } else .{ "", "" };
        const with_port = std.fmt.bufPrint(&room, "{s}{s}{s}:{d}", .{ open, target.host, close, target.port }) catch return null;
        const map = for (self.maps) |*map| {
            if (matches(map.pattern, target.host) or matches(map.pattern, with_port)) break map;
        } else return null;
        for (self.excluded) |pattern| if (matches(pattern, target.host)) return null;
        return map.to;
    }
};

/// One rule: "MAP <pattern> <place>", or "EXCLUDE <pattern>", which has no place.
const Read = struct {
    pattern: []const u8,
    place: ?Place,

    /// Null: nothing stands between two commas.
    fn of(rule: []const u8) error{InvalidHostRules}!?Read {
        var words = std.mem.tokenizeAny(u8, rule, " \t\r\n");
        const kind = words.next() orelse return null;
        const pattern = words.next() orelse return error.InvalidHostRules;
        const place: ?Place = if (std.ascii.eqlIgnoreCase(kind, "exclude"))
            null
        else if (std.ascii.eqlIgnoreCase(kind, "map"))
            try .of(words.next() orelse return error.InvalidHostRules)
        else
            return error.InvalidHostRules;
        if (words.next() != null) return error.InvalidHostRules;
        return .{ .pattern = pattern, .place = place };
    }
};

/// What a rule maps to: "<host>" or "<host>:<port>", without a port the URL's own.
const Place = struct {
    /// Null: nowhere, the name is not found.
    host: ?[]const u8,
    port: ?u16 = null,

    fn of(text: []const u8) error{InvalidHostRules}!Place {
        // Chrome 160's own spelling, and the one that its documentation has.
        if (std.ascii.eqlIgnoreCase(text, "^NOTFOUND") or std.ascii.eqlIgnoreCase(text, "~NOTFOUND")) return .{ .host = null };
        const to = proxy_rules.hostAndPort(text) orelse return error.InvalidHostRules;
        const host = proxy_rules.stripBrackets(to.host);
        if (host.len == 0 or std.mem.indexOfAny(u8, host, "/?#@[]") != null) return error.InvalidHostRules;
        if (isIpv6(host) and proxy_rules.parseIp(host) == null) return error.InvalidHostRules;
        return .{ .host = host, .port = to.port };
    }

    fn where(self: Place, arena: Allocator) Allocator.Error![:0]const u8 {
        const host = self.host orelse return ConnectTo.nowhere;
        const open, const close = if (isIpv6(host)) .{ "[", "]" } else .{ "", "" };
        const port = self.port orelse return std.fmt.allocPrintSentinel(arena, "::{s}{s}{s}:", .{ open, host, close }, 0);
        return std.fmt.allocPrintSentinel(arena, "::{s}{s}{s}:{d}", .{ open, host, close, port }, 0);
    }
};

fn isIpv6(host: []const u8) bool {
    return std.mem.indexOfScalar(u8, host, ':') != null;
}

/// The longest that a host with its port is here: a name has 253 characters at most, and an address less.
const max_text = 300;

/// `pattern` with `*` for any run, and `?` for one character or none.
fn matches(pattern: []const u8, text: []const u8) bool {
    if (text.len > max_text) return false;
    // How much of the text what was read of the pattern can stand for.
    var ends: std.StaticBitSet(max_text + 1) = .empty;
    ends.set(0);
    for (pattern) |char| {
        const first = ends.findFirstSet() orelse return false;
        if (char == '*') {
            ends.setRangeValue(.{ .start = first, .end = text.len + 1 }, true);
            continue;
        }
        var at = text.len;
        while (true) : (at -= 1) {
            const goes_on = at > first and ends.isSet(at - 1) and (char == '?' or char == text[at - 1]);
            ends.setValue(at, goes_on or (char == '?' and ends.isSet(at)));
            if (at == first) break;
        }
    }
    return ends.isSet(text.len);
}

test "a pattern has wildcards, and the first rule that fits a host, or a host and its port, says where its connection goes" {
    const testing = std.testing;
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "*", "", true },               .{ "*.test", "a.test", true }, .{ "*.test", "test", false },
        .{ "*.test", "a.test.b", false }, .{ "a*b*c", "aXbYbZc", true }, .{ "a*b*c", "aXbYbZ", false },
        .{ "a?c", "abc", true },          .{ "a?c", "ac", true },        .{ "a?c", "abbc", false },
        .{ "a?", "a", true },             .{ "*?b", "aab", true },       .{ "??", "", true },
    }) |row| try testing.expectEqual(row[2], matches(row[0], row[1]));

    var rules = try HostRules.parse(testing.allocator, " MAP *.Test 127.0.0.1 ,map shop.example:8443 10.0.0.5:9000,, EXCLUDE left.test, MAP v6.example [::1]:80, MAP gone.example ~NOTFOUND, MAP * other.example");
    defer rules.deinit();
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "http://a.test/", "::127.0.0.1:" },
        .{ "wss://a.b.test:81/x?y", "::127.0.0.1:" },
        .{ "https://shop.example:8443/", "::10.0.0.5:9000" },
        // Its port is another.
        .{ "https://shop.example/", "::other.example:" },
        .{ "http://left.test/", null },
        .{ "http://v6.example/", "::[::1]:80" },
        .{ "http://gone.example/", ConnectTo.nowhere },
        .{ "http://[::1]/", "::other.example:" },
        .{ "about:blank", null },
    }) |row| {
        const to = rules.connectTo(row[0]);
        try testing.expectEqualDeep(row[1], if (to) |its| @as(?[]const u8, std.mem.span(its.where)) else null);
    }
    // What is no rule is left out and said, and the others count.
    var some = try HostRules.parse(testing.allocator, "MAP a :80,*.test 127.0.0.1, MAP *.test, MAP *.test 127.0.0.1 80, MAP a b:99999, EXCLUDE,, EXCLUDE a b, MAP a [::1, MAP a http://b/, MAP c.test d.test");
    defer some.deinit();
    try testing.expectEqual(1, some.maps.len);
    try testing.expectEqualStrings("::d.test:", std.mem.span(some.connectTo("http://c.test/").?.where));
    var unread = HostRules.unread(some.text);
    for ([_][]const u8{ "MAP a :80", "*.test 127.0.0.1", "MAP *.test", "MAP *.test 127.0.0.1 80", "MAP a b:99999", "EXCLUDE", "EXCLUDE a b", "MAP a [::1", "MAP a http://b/" }) |none| try testing.expectEqualStrings(none, unread.next().?);
    try testing.expectEqual(null, unread.next());
    // Playwright's: "EXCLUDE" of a host that there is not, and no MAP.
    var quoted = try HostRules.parse(testing.allocator, "\"MAP * ~NOTFOUND , EXCLUDE localhost\"");
    defer quoted.deinit();
    try testing.expectEqual(null, quoted.connectTo("http://a.test/"));
}
