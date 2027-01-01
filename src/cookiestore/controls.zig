//! Whether what is below a page of another site has the cookies of its site that are in no partition: a setting of a Browser, or of a Profile, whose jar has it (`CookieJar.controls`).
//!
//! They are there as it comes (the user's choice of October 12, 2026), as in Chrome 160 as it is installed; Firefox and Safari keep them apart. A host, a CDP client (`Network.setCookieControls`) or
//! WebDriver's "Set Storage Access" (Storage Access API 8.1) says otherwise, for every site or for a pair of the site at the top and the one below it. What is partitioned (CHIPS) is there always, and
//! so are all of them for who has storage access (`PartitionKey.has_storage_access`).

const std = @import("std");
const dropping = @import("dropping");
const Allocator = std.mem.Allocator;
const PartitionKey = @import("cookie.zig").PartitionKey;
const domain_matching = @import("domain_matching.zig");

/// (A third one would be Firefox's: a jar of its own for each site at the top.)
pub const Access = enum { allow, block };

/// Under the jar's lock.
pub const CookieControls = struct {
    /// What is said of no pair.
    others: Access = .allow,
    /// The last one that is of a pair holds.
    pairs: std.ArrayList(Pair) = .empty,

    const Pair = struct {
        /// "scheme://registrable domain"; null: every one. OWNED.
        top_level_site: ?[]u8,
        /// A registrable domain; null: every one. OWNED.
        domain: ?[]u8,
        access: Access,

        fn deinit(self: *Pair, allocator: Allocator) void {
            if (self.top_level_site) |site| allocator.free(site);
            if (self.domain) |domain| allocator.free(domain);
        }

        fn isOf(self: *const Pair, top_level_site: ?[]const u8, domain: ?[]const u8) bool {
            return isSame(self.top_level_site, top_level_site) and isSame(self.domain, domain);
        }

        fn isSame(a: ?[]const u8, b: ?[]const u8) bool {
            return if (a) |one| std.ascii.eqlIgnoreCase(one, b orelse return false) else b == null;
        }
    };

    pub fn deinit(self: *CookieControls, allocator: Allocator) void {
        self.forget(allocator);
        self.pairs.deinit(allocator);
    }

    fn forget(self: *CookieControls, allocator: Allocator) void {
        for (self.pairs.items) |*pair| pair.deinit(allocator);
        dropping.all(&self.pairs);
    }

    /// From now on `access` is what `domain`, a host's registrable one or null for every one, has below `top_level_site`, or null for below every one. For all of them it is all that is said.
    pub fn set(self: *CookieControls, allocator: Allocator, top_level_site: ?[]const u8, domain: ?[]const u8, access: Access) Allocator.Error!void {
        if (top_level_site == null and domain == null) {
            self.forget(allocator);
            self.others = access;
            return;
        }
        var pair: Pair = .{ .top_level_site = null, .domain = null, .access = access };
        errdefer pair.deinit(allocator);
        if (top_level_site) |site| pair.top_level_site = try allocator.dupe(u8, site);
        if (domain) |its| pair.domain = try allocator.dupe(u8, its);
        try self.pairs.ensureUnusedCapacity(allocator, 1);
        for (self.pairs.items, 0..) |*old, i| if (old.isOf(top_level_site, domain)) {
            old.deinit(allocator);
            _ = self.pairs.orderedRemove(i);
            break;
        };
        self.pairs.appendAssumeCapacity(pair);
    }

    /// Whether anything is kept from anybody: no site is compared for a Browser that said nothing.
    pub fn any(self: *const CookieControls) bool {
        return self.others == .block or self.pairs.items.len != 0;
    }

    /// Whether the cookies of `host` that are in no partition are kept from `user`, who would use them (same_site.partitionOf); null: it is below no site, which is nobody's page.
    pub fn blocks(self: *const CookieControls, allocator: Allocator, user: ?PartitionKey, host: []const u8) Allocator.Error!bool {
        if (!self.any()) return false;
        const its = user orelse return false;
        if (!its.has_cross_site_ancestor or its.has_storage_access) return false;
        return try self.accessOf(allocator, its.top_level_site, host) == .block;
    }

    /// What is said of `host` below `top_level_site`.
    pub fn accessOf(self: *const CookieControls, allocator: Allocator, top_level_site: []const u8, host: []const u8) Allocator.Error!Access {
        var i = self.pairs.items.len;
        while (i != 0) {
            i -= 1;
            const pair = &self.pairs.items[i];
            if (pair.top_level_site) |site| if (!std.ascii.eqlIgnoreCase(site, top_level_site)) continue;
            if (pair.domain) |domain| {
                const its = try domain_matching.siteDomain(allocator, host);
                defer allocator.free(its);
                if (!std.ascii.eqlIgnoreCase(domain, its)) continue;
            }
            return pair.access;
        }
        return self.others;
    }
};

test "the last word of a pair of sites holds, and the one of all of them ends the others" {
    const allocator = std.testing.allocator;
    var controls: CookieControls = .{};
    defer controls.deinit(allocator);
    const Row = struct { ?[]const u8, []const u8, bool };
    const expect = struct {
        fn expect(its: *const CookieControls, rows: []const Row) !void {
            for (rows) |row| {
                var user: PartitionKey = .initBorrowed(row[0] orelse "");
                user.has_cross_site_ancestor = true;
                try std.testing.expectEqual(row[2], try its.blocks(std.testing.allocator, if (row[0] == null) null else user, row[1]));
                user.has_storage_access = true;
                try std.testing.expect(!try its.blocks(std.testing.allocator, user, row[1]));
                user = .initBorrowed(user.top_level_site);
                try std.testing.expect(!try its.blocks(std.testing.allocator, user, row[1]));
            }
        }
    }.expect;
    try expect(&controls, &.{.{ "https://top.test", "www.shop.test", false }});
    try controls.set(allocator, null, null, .block);
    try expect(&controls, &.{ .{ "https://top.test", "www.shop.test", true }, .{ null, "shop.test", false } });
    try controls.set(allocator, "https://top.test", "shop.test", .allow);
    try controls.set(allocator, null, "bank.test", .allow);
    try controls.set(allocator, "https://top.test", null, .block);
    try expect(&controls, &.{ .{ "https://top.test", "www.shop.test", true }, .{ "https://other.test", "www.shop.test", true }, .{ "https://other.test", "bank.test", false }, .{ "https://top.test", "bank.test", true } });
    try controls.set(allocator, "https://top.test", "shop.test", .allow);
    try std.testing.expectEqual(@as(usize, 3), controls.pairs.items.len);
    try expect(&controls, &.{.{ "https://top.test", "www.shop.test", false }});
    try controls.set(allocator, null, null, .allow);
    try expect(&controls, &.{ .{ "https://top.test", "www.shop.test", false }, .{ "https://top.test", "bank.test", false } });
    try std.testing.expect(!controls.any());
}
