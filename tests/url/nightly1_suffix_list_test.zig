//! The list of public suffixes is the newest one, in the form in which hosts are compared (GitHub #1627, #1629;
//! docs/releasing.md, "The list of public suffixes").
const std = @import("std");
const url = @import("url");
const testing = std.testing;

/// The registrable domain of what a page calls `text`, through the host parser as a URL goes: null for a host that has
/// none, and for text that is no host.
fn registrableOf(text: []const u8) !?[]const u8 {
    const host = url.host_parser.parseHost(testing.allocator, text, false, null) catch |err| return if (err == error.OutOfMemory) err else null;
    defer host.deinit(testing.allocator);
    return url.public_suffix.getRegistrableDomain(testing.allocator, host);
}

fn expectRegistrable(text: []const u8, expected: ?[]const u8) !void {
    const actual = try registrableOf(text);
    defer if (actual) |domain| testing.allocator.free(domain);
    errdefer std.debug.print("{s}: {?s}, not {?s}\n", .{ text, actual, expected });
    try testing.expectEqual(expected == null, actual == null);
    if (expected) |domain| try testing.expectEqualStrings(domain, actual.?);
}

test "a rule that came after November 2025: a shared host's customers are sites of their own" {
    // abyme.dev, in the part of the list that companies ask for.
    try expectRegistrable("shop.abyme.dev", "shop.abyme.dev");
    try expectRegistrable("www.shop.abyme.dev", "shop.abyme.dev");
    try expectRegistrable("abyme.dev", null);
    // *.aivencloud.com, a rule for each name below.
    try expectRegistrable("db.shop.aivencloud.com", "db.shop.aivencloud.com");
}

test "a rule that came after November 2025: a registry's names are sites of their own" {
    // Fiji: edu.fj is for schools, and two of them were one site.
    try expectRegistrable("www.one.edu.fj", "one.edu.fj");
    try expectRegistrable("www.other.edu.fj", "other.edu.fj");
    try expectRegistrable("edu.fj", null);
    // Cambodia: *.kh went, and kh with the names that it has below it came.
    try expectRegistrable("www.example.kh", "example.kh");
    try expectRegistrable("www.example.com.kh", "example.com.kh");
}

test "a rule that is gone: what was a shared host is one site" {
    try expectRegistrable("one.deta.app", "deta.app");
    try expectRegistrable("deta.app", "deta.app");
}

/// tests/test_psl.txt of https://github.com/publicsuffix/list as it is there, to put a newer one in its place.
const vectors =
    \\// Any copyright is dedicated to the Public Domain.
    \\// https://creativecommons.org/publicdomain/zero/1.0/
    \\
    \\// null input.
    \\checkPublicSuffix(null, null);
    \\// Mixed case.
    \\checkPublicSuffix('COM', null);
    \\checkPublicSuffix('example.COM', 'example.com');
    \\checkPublicSuffix('WwW.example.COM', 'example.com');
    \\// Leading dot.
    \\checkPublicSuffix('.com', null);
    \\checkPublicSuffix('.example', null);
    \\checkPublicSuffix('.example.com', null);
    \\checkPublicSuffix('.example.example', null);
    \\// Unlisted TLD.
    \\checkPublicSuffix('example', null);
    \\checkPublicSuffix('example.example', 'example.example');
    \\checkPublicSuffix('b.example.example', 'example.example');
    \\checkPublicSuffix('a.b.example.example', 'example.example');
    \\// Listed, but non-Internet, TLD.
    \\//checkPublicSuffix('local', null);
    \\//checkPublicSuffix('example.local', null);
    \\//checkPublicSuffix('b.example.local', null);
    \\//checkPublicSuffix('a.b.example.local', null);
    \\// TLD with only 1 rule.
    \\checkPublicSuffix('biz', null);
    \\checkPublicSuffix('domain.biz', 'domain.biz');
    \\checkPublicSuffix('b.domain.biz', 'domain.biz');
    \\checkPublicSuffix('a.b.domain.biz', 'domain.biz');
    \\// TLD with some 2-level rules.
    \\checkPublicSuffix('com', null);
    \\checkPublicSuffix('example.com', 'example.com');
    \\checkPublicSuffix('b.example.com', 'example.com');
    \\checkPublicSuffix('a.b.example.com', 'example.com');
    \\checkPublicSuffix('uk.com', null);
    \\checkPublicSuffix('example.uk.com', 'example.uk.com');
    \\checkPublicSuffix('b.example.uk.com', 'example.uk.com');
    \\checkPublicSuffix('a.b.example.uk.com', 'example.uk.com');
    \\checkPublicSuffix('test.ac', 'test.ac');
    \\// TLD with only 1 (wildcard) rule.
    \\checkPublicSuffix('mm', null);
    \\checkPublicSuffix('c.mm', null);
    \\checkPublicSuffix('b.c.mm', 'b.c.mm');
    \\checkPublicSuffix('a.b.c.mm', 'b.c.mm');
    \\// More complex TLD.
    \\checkPublicSuffix('jp', null);
    \\checkPublicSuffix('test.jp', 'test.jp');
    \\checkPublicSuffix('www.test.jp', 'test.jp');
    \\checkPublicSuffix('ac.jp', null);
    \\checkPublicSuffix('test.ac.jp', 'test.ac.jp');
    \\checkPublicSuffix('www.test.ac.jp', 'test.ac.jp');
    \\checkPublicSuffix('kyoto.jp', null);
    \\checkPublicSuffix('test.kyoto.jp', 'test.kyoto.jp');
    \\checkPublicSuffix('ide.kyoto.jp', null);
    \\checkPublicSuffix('b.ide.kyoto.jp', 'b.ide.kyoto.jp');
    \\checkPublicSuffix('a.b.ide.kyoto.jp', 'b.ide.kyoto.jp');
    \\checkPublicSuffix('c.kobe.jp', null);
    \\checkPublicSuffix('b.c.kobe.jp', 'b.c.kobe.jp');
    \\checkPublicSuffix('a.b.c.kobe.jp', 'b.c.kobe.jp');
    \\checkPublicSuffix('city.kobe.jp', 'city.kobe.jp');
    \\checkPublicSuffix('www.city.kobe.jp', 'city.kobe.jp');
    \\// TLD with a wildcard rule and exceptions.
    \\checkPublicSuffix('ck', null);
    \\checkPublicSuffix('test.ck', null);
    \\checkPublicSuffix('b.test.ck', 'b.test.ck');
    \\checkPublicSuffix('a.b.test.ck', 'b.test.ck');
    \\checkPublicSuffix('www.ck', 'www.ck');
    \\checkPublicSuffix('www.www.ck', 'www.ck');
    \\// US K12.
    \\checkPublicSuffix('us', null);
    \\checkPublicSuffix('test.us', 'test.us');
    \\checkPublicSuffix('www.test.us', 'test.us');
    \\checkPublicSuffix('ak.us', null);
    \\checkPublicSuffix('test.ak.us', 'test.ak.us');
    \\checkPublicSuffix('www.test.ak.us', 'test.ak.us');
    \\checkPublicSuffix('k12.ak.us', null);
    \\checkPublicSuffix('test.k12.ak.us', 'test.k12.ak.us');
    \\checkPublicSuffix('www.test.k12.ak.us', 'test.k12.ak.us');
    \\// IDN labels.
    \\checkPublicSuffix('食狮.com.cn', '食狮.com.cn');
    \\checkPublicSuffix('食狮.公司.cn', '食狮.公司.cn');
    \\checkPublicSuffix('www.食狮.公司.cn', '食狮.公司.cn');
    \\checkPublicSuffix('shishi.公司.cn', 'shishi.公司.cn');
    \\checkPublicSuffix('公司.cn', null);
    \\checkPublicSuffix('食狮.中国', '食狮.中国');
    \\checkPublicSuffix('www.食狮.中国', '食狮.中国');
    \\checkPublicSuffix('shishi.中国', 'shishi.中国');
    \\checkPublicSuffix('中国', null);
    \\// Same as above, but punycoded.
    \\checkPublicSuffix('xn--85x722f.com.cn', 'xn--85x722f.com.cn');
    \\checkPublicSuffix('xn--85x722f.xn--55qx5d.cn', 'xn--85x722f.xn--55qx5d.cn');
    \\checkPublicSuffix('www.xn--85x722f.xn--55qx5d.cn', 'xn--85x722f.xn--55qx5d.cn');
    \\checkPublicSuffix('shishi.xn--55qx5d.cn', 'shishi.xn--55qx5d.cn');
    \\checkPublicSuffix('xn--55qx5d.cn', null);
    \\checkPublicSuffix('xn--85x722f.xn--fiqs8s', 'xn--85x722f.xn--fiqs8s');
    \\checkPublicSuffix('www.xn--85x722f.xn--fiqs8s', 'xn--85x722f.xn--fiqs8s');
    \\checkPublicSuffix('shishi.xn--fiqs8s', 'shishi.xn--fiqs8s');
    \\checkPublicSuffix('xn--fiqs8s', null);
;

test "publicsuffix.org's own test vectors, all of them" {
    var lines = std.mem.splitScalar(u8, vectors, '\n');
    var checked: usize = 0;
    var failed: usize = 0;
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "checkPublicSuffix(")) continue;
        const arguments = line["checkPublicSuffix(".len..std.mem.lastIndexOfScalar(u8, line, ')').?];
        const comma = std.mem.indexOf(u8, arguments, ", ").?;
        const input = unquoted(arguments[0..comma]) orelse continue;
        const expected: ?[]const u8 = if (unquoted(arguments[comma + 2 ..])) |text| blk: {
            const host = try url.host_parser.parseHost(testing.allocator, text, false, null);
            break :blk host.domain;
        } else null;
        defer if (expected) |domain| testing.allocator.free(domain);
        checked += 1;
        expectRegistrable(input, expected) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => failed += 1,
        };
    }
    try testing.expectEqual(@as(usize, 0), failed);
    try testing.expectEqual(@as(usize, 77), checked);
}

fn unquoted(text: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, text, "null")) return null;
    return text[1 .. text.len - 1];
}

test "every rule is written as the host parser writes a host" {
    // A rule in any other form never matches one.
    const rules = url.public_suffix.rules;
    var other: usize = 0;
    for (0..rules.count()) |i| {
        const rule = rules.rule(i);
        const name = if (std.mem.startsWith(u8, rule, "*.")) rule[2..] else if (rule[0] == '!') rule[1..] else rule;
        const host = try url.host_parser.parseHost(testing.allocator, name, false, null);
        defer host.deinit(testing.allocator);
        if (std.mem.eql(u8, name, host.domain)) continue;
        if (other < 3) std.debug.print("{s}: hosts are written {s}\n", .{ rule, host.domain });
        other += 1;
    }
    try testing.expectEqual(@as(usize, 0), other);
}
