//! A page finds again what it stored after its host has become a public suffix,
//! or has stopped being one (GitHub #1628). A profile names a page's storage by
//! its origin and by the site at the top, and which site that is comes from the
//! list of public suffixes: a page of https://shop.abyme.dev was of the site
//! https://abyme.dev until abyme.dev came into the list, and is a site of its
//! own since.
//!
//! Each `Session` here is a Browser's on one profile directory: the keys that it
//! asks with are those that its list gives. (Cache Storage's part of this is
//! tests/service_worker/nightly1_older_names_test.zig.)

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const storage = @import("storage");
const fakes = @import("idb_fake_agent.zig");
const idb = storage.indexeddb;
const StorageKey = storage.StorageKey;

const shop = "https://shop.abyme.dev";
/// The page's key by a list that has no rule for abyme.dev, and by one that has.
const without_rule = StorageKey.initBorrowed(shop, "https://abyme.dev", false);
const with_rule = StorageKey.initBorrowed(shop, "https://shop.abyme.dev", false);

/// One widget in the pages of two of abyme.dev's customers: by the first list
/// the two pages are one site, by the second they are two.
const widget = "https://widget.example";
const widget_in_both = StorageKey.initBorrowed(widget, "https://abyme.dev", true);
const widget_in_shop = StorageKey.initBorrowed(widget, "https://shop.abyme.dev", true);
const widget_in_other = StorageKey.initBorrowed(widget, "https://other.abyme.dev", true);

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

const Profile = struct {
    tmp: testing.TmpDir,
    directory: []u8,

    fn init() !Profile {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        return .{ .tmp = tmp, .directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" }) };
    }

    fn deinit(self: *Profile) void {
        testing.allocator.free(self.directory);
        self.tmp.cleanup();
    }
};

const Session = struct {
    browser: *platform.BrowserPlatform,
    areas: storage.UserAgentStorage,
    databases: idb.IDBServer,
    sequence: storage.StorageSequence,
    agent: fakes.FakeAgent,

    /// `self` stays where it is until `end`.
    fn start(self: *Session, profile: *const Profile) !void {
        return self.startWith(profile, testing.allocator);
    }

    /// `platforms` is the platform's allocator.
    fn startWith(self: *Session, profile: *const Profile, platforms: std.mem.Allocator) !void {
        self.* = .{
            .browser = try platform.createBrowserPlatform(platforms, &.{ .profile_dir = platform.Str.from(profile.directory) }, .{ .context = null, .post = ignoreEvent }),
            .areas = .init(testing.allocator),
            .databases = .init(testing.allocator),
            .sequence = .init(testing.allocator),
            .agent = .init(testing.allocator),
        };
        try self.sequence.start();
        try self.areas.attachProfile(self.browser, null, &self.sequence);
        try self.databases.attachPlatform(self.browser);
        self.databases.attachSequence(&self.sequence);
    }

    /// As a Browser ends: what is not yet written is written.
    fn end(self: *Session) void {
        self.areas.flushProfile();
        self.sequence.deinit();
        self.agent.deinit();
        self.databases.deinit();
        self.areas.deinit();
        platform.destroyBrowserPlatform(self.browser);
    }

    fn local(self: *Session, key: StorageKey) !storage.StorageProxyMap {
        return (try storage.obtainLocalStorageBottleMap(&self.areas, key, .localStorage)) orelse error.NoArea;
    }

    /// A page of `key` makes a database at version 1, with a store in it.
    fn makeDatabase(self: *Session, key: StorageKey, name: []const u8) !void {
        const allocator = testing.allocator;
        const database = try self.databases.uniqueDatabase(key, name);
        defer self.databases.release(database);
        const connection = (try self.databases.openConnection(database, 1, false, allocator, self.agent.endpoint())).connection;
        defer connection.releaseHeapOwnership();
        var upgrade = idb.IDBTransaction.init(allocator, connection, &.{}, .versionchange);
        defer upgrade.deinit();
        connection.version_change_transaction = &upgrade;
        defer connection.version_change_transaction = null;
        const store = try connection.createObjectStore("s", .{});
        store.deinit();
        allocator.destroy(store);
        try upgrade.commit();
    }

    /// What `indexedDB.databases()` tells a page of `key`: the names in order.
    fn expectDatabases(self: *Session, key: StorageKey, expected: []const []const u8) !void {
        const infos = try self.databases.databaseInfos(key, testing.allocator);
        defer {
            for (infos) |info| testing.allocator.free(info.name);
            testing.allocator.free(infos);
        }
        try testing.expectEqual(expected.len, infos.len);
        for (expected) |name| {
            for (infos) |info| {
                if (std.mem.eql(u8, info.name, name)) break;
            } else {
                std.debug.print("no database {s}\n", .{name});
                return error.TestExpectedEqual;
            }
            // And it opens at its version, with what it holds.
            const database = try self.databases.uniqueDatabase(key, name);
            defer self.databases.release(database);
            try testing.expectEqual(@as(u64, 1), self.databases.currentVersion(database));
        }
    }
};

/// An item as another version of Crane left it: under `name`, whatever this one
/// would call it.
fn leaveItem(profile: *const Profile, name: []const u8, item: []const u8, value: []const u8) !void {
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(profile.directory) }, .{ .context = null, .post = ignoreEvent });
    defer platform.destroyBrowserPlatform(browser);
    const store = try platform.openStore(browser, platform.Str.from("local_storage"), .{});
    defer platform.closeStore(store);
    const transaction = try platform.beginTransaction(store, .write);
    const key = try std.mem.concat(testing.allocator, u8, &.{ name, "\x00", item });
    defer testing.allocator.free(key);
    platform.storePut(transaction, platform.Bytes.from(key), platform.Bytes.from(value)) catch |err| {
        platform.abortTransaction(transaction);
        return err;
    };
    try platform.commitTransaction(transaction);
}

test "localStorage is found again after the host became a public suffix, and by the version before after that" {
    try foundAgain(without_rule, with_rule);
}

test "localStorage is found again after the host stopped being a public suffix, and by the version before after that" {
    try foundAgain(with_rule, without_rule);
}

fn foundAgain(before: StorageKey, after: StorageKey) !void {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile);
        defer session.end();
        const page = try session.local(before);
        try page.set("login", "1");
        try page.set("cart", "book");
    }
    {
        try session.start(&profile);
        defer session.end();
        const page = try session.local(after);
        try testing.expectEqual(@as(usize, 2), page.count());
        try testing.expectEqualStrings("1", page.get("login").?);
        try page.set("login", "2");
        try testing.expect(page.delete("cart"));
    }
    // --rollback.
    {
        try session.start(&profile);
        defer session.end();
        const page = try session.local(before);
        try testing.expectEqual(@as(usize, 1), page.count());
        try testing.expectEqualStrings("2", page.get("login").?);
        try page.set("login", "3");
    }
    {
        try session.start(&profile);
        defer session.end();
        const page = try session.local(after);
        try testing.expectEqual(@as(usize, 1), page.count());
        try testing.expectEqualStrings("3", page.get("login").?);
        // Emptied, it stays empty: the area is one, not two.
        page.clear();
    }
    try session.start(&profile);
    defer session.end();
    try testing.expectEqual(@as(usize, 0), (try session.local(after)).count());
    try testing.expectEqual(@as(usize, 0), (try session.local(before)).count());
}

test "a page inside another site's page has the storage of the site that the list gives, never the one that two had together" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile);
        defer session.end();
        try (try session.local(widget_in_both)).set("visitor", "seen in both");
        try session.makeDatabase(widget_in_both, "visits");
    }
    {
        try session.start(&profile);
        defer session.end();
        try testing.expectEqual(@as(usize, 0), (try session.local(widget_in_shop)).count());
        try testing.expectEqual(@as(usize, 0), (try session.local(widget_in_other)).count());
        try session.expectDatabases(widget_in_shop, &.{});
        try session.expectDatabases(widget_in_other, &.{});
        try testing.expectEqual(@as(usize, 0), (try session.local(.initBorrowed(widget, widget, false))).count());
        try (try session.local(widget_in_shop)).set("visitor", "seen in the shop");
    }
    try session.start(&profile);
    defer session.end();
    try testing.expectEqualStrings("seen in the shop", (try session.local(widget_in_shop)).get("visitor").?);
    try testing.expectEqual(@as(usize, 0), (try session.local(widget_in_other)).count());
    // What the two had together is where it was, for the version that asks.
    try testing.expectEqualStrings("seen in both", (try session.local(widget_in_both)).get("visitor").?);
    try session.expectDatabases(widget_in_both, &.{"visits"});
}

test "what the page's own name holds comes first, and of two older ones that of the longer site" {
    var profile = try Profile.init();
    defer profile.deinit();
    const www = "https://www.shop.abyme.dev:8443";
    const key = StorageKey.initBorrowed(www, "https://shop.abyme.dev", false);
    try leaveItem(&profile, www ++ " https://abyme.dev 0", "from", "the shorter");
    // Of another origin, below another site's page, and of a site that was
    // never the page's: none of them is ever looked at.
    try leaveItem(&profile, "https://www.shop.abyme.dev https://www.shop.abyme.dev 0", "from", "another port");
    try leaveItem(&profile, www ++ " https://www.shop.abyme.dev 1", "from", "a page between");
    try leaveItem(&profile, www ++ " https://byme.dev 0", "from", "another site");
    try expectFrom(&profile, key, "the shorter");
    try leaveItem(&profile, www ++ " https://www.shop.abyme.dev 0", "from", "the longer");
    try expectFrom(&profile, key, "the longer");
    try leaveItem(&profile, www ++ " https://shop.abyme.dev 0", "from", "its own");
    try expectFrom(&profile, key, "its own");
}

fn expectFrom(profile: *const Profile, key: StorageKey, expected: []const u8) !void {
    var session: Session = undefined;
    try session.start(profile);
    defer session.end();
    try testing.expectEqualStrings(expected, (try session.local(key)).get("from").?);
}

test "databases are found again, and new ones are with them" {
    for ([_][2]StorageKey{ .{ without_rule, with_rule }, .{ with_rule, without_rule } }) |keys| {
        const before, const after = keys;
        var profile = try Profile.init();
        defer profile.deinit();
        var session: Session = undefined;
        {
            try session.start(&profile);
            defer session.end();
            try session.makeDatabase(before, "books");
        }
        // Asked for by its name first, then in the list of all.
        {
            try session.start(&profile);
            defer session.end();
            const database = try session.databases.uniqueDatabase(after, "books");
            defer session.databases.release(database);
            try testing.expectEqual(@as(u64, 1), session.databases.currentVersion(database));
            try session.makeDatabase(after, "orders");
        }
        {
            try session.start(&profile);
            defer session.end();
            try session.expectDatabases(after, &.{ "books", "orders" });
        }
        // --rollback.
        {
            try session.start(&profile);
            defer session.end();
            try session.expectDatabases(before, &.{ "books", "orders" });
        }
        // Clear-Site-Data.
        {
            try session.start(&profile);
            defer session.end();
            session.databases.clear(after);
        }
        try session.start(&profile);
        defer session.end();
        try session.expectDatabases(after, &.{});
        try session.expectDatabases(before, &.{});
    }
}

/// What the platform made while a page of `key`, which has nothing stored, asked
/// for its items, for the list of its databases, and for one by its name: one
/// thing for each transaction, and one for each walk over a store.
fn asksOf(session: *Session, made: *const testing.FailingAllocator, key: StorageKey) ![3]usize {
    const start = made.allocations;
    try testing.expectEqual(@as(usize, 0), (try session.local(key)).count());
    const items = made.allocations;
    try session.expectDatabases(key, &.{});
    const list = made.allocations;
    session.databases.release(try session.databases.uniqueDatabase(key, "books"));
    return .{ items - start, list - items, made.allocations - list };
}

test "a page that has nothing stored asks each store once, however many names it could have had" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile);
        defer session.end();
        try (try session.local(with_rule)).set("login", "1");
        try session.makeDatabase(with_rule, "books");
    }
    var made: testing.FailingAllocator = .init(testing.allocator, .{});
    try session.startWith(&profile, made.allocator());
    defer session.end();
    // The first of all finds the stores not yet open.
    _ = try asksOf(&session, &made, widget_in_shop);
    const books = "https://www.books.example.co.uk";
    // Inside another site's page it has one name, and three more in its own.
    const one = try asksOf(&session, &made, .initBorrowed(books, "https://shop.abyme.dev", true));
    const four = try asksOf(&session, &made, .initBorrowed(books, "https://example.co.uk", false));
    try testing.expectEqual(one[0], four[0]);
    try testing.expectEqual(one[1], four[1]);
    // The list has looked for the names. Nobody else writes to the profile as long
    // as this browser has it, so a database's opening does not look again.
    try testing.expectEqual(one[2], four[2]);
}

test "the names that a page's storage may have had: its own origin's, with each site that a list can give its host" {
    const Case = struct { key: StorageKey, names: []const []const u8 };
    for ([_]Case{
        .{ .key = without_rule, .names = &.{shop ++ " https://shop.abyme.dev 0"} },
        .{ .key = with_rule, .names = &.{shop ++ " https://abyme.dev 0"} },
        .{ .key = .initBorrowed("http://a.b.example.co.uk:81", "http://example.co.uk", false), .names = &.{
            "http://a.b.example.co.uk:81 http://a.b.example.co.uk 0",
            "http://a.b.example.co.uk:81 http://b.example.co.uk 0",
            "http://a.b.example.co.uk:81 http://co.uk 0",
        } },
        // Its host is the site, by any list.
        .{ .key = .initBorrowed("https://example.com", "https://example.com", false), .names = &.{} },
        .{ .key = .initBorrowed("http://localhost:3000", "http://localhost", false), .names = &.{} },
        .{ .key = .initBorrowed("http://127.0.0.1:3000", "http://127.0.0.1", false), .names = &.{} },
        .{ .key = .initBorrowed("http://[::1]:3000", "http://[::1]", false), .names = &.{} },
        .{ .key = .initBorrowed("file://", "file://", false), .names = &.{} },
        // Inside another site's page, and no storage key at all.
        .{ .key = widget_in_shop, .names = &.{} },
        .{ .key = .initBorrowed(shop, "https://shop.abyme.dev", true), .names = &.{} },
        .{ .key = .initBorrowed("null", "https://shop.abyme.dev", false), .names = &.{} },
        .{ .key = .initBorrowed(shop, "", false), .names = &.{} },
    }) |case| {
        const names = try case.key.olderNames(testing.allocator);
        defer StorageKey.freeNames(testing.allocator, names);
        errdefer std.debug.print("{s} below {s}\n", .{ case.key.origin, case.key.top_level_site });
        try testing.expectEqualDeep(case.names, @as([]const []const u8, names));
    }
}
