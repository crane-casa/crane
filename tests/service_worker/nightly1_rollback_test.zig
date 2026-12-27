//! A profile directory that an older Crane and a newer one use by turns, as after
//! a `--rollback` (GitHub #1696, #1697). The older ones do not change any more.
//! 0.1.0 reads every entry of a cache, gives up at a form of record that it does
//! not know, and keeps no index. The nightlies of December 26 and 27, 2026 keep
//! an index and trust it.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const storage = @import("storage");
const store = @import("service_worker").cache.store;
const records = @import("service_worker").cache.records;

/// The Cache Storage of a profile that the published 0.1.0, the nightly of
/// December 26, 2026 and 0.1.0 again used, by a page of theirs. 0.1.0 made five
/// caches. The nightly looked into "read", "changed" and "gone", added /two to
/// "added" and made "new". Then 0.1.0 added /later to "left" and "read", replaced
/// /one in "changed" and deleted /two there, and deleted "gone" and "new".
const there_and_back = @embedFile("fixtures/cache_storage_there_and_back.sqlite");
const storage_key = "https://www.example.com https://example.com 0";
const site = "https://www.example.com";

/// Where 0.1.0 has an entry in the store, and the last form of record that it
/// reads.
const older_entry = 0x02;
const older_form = 2;

fn ignoreEvent(_: ?*anyopaque, _: *const platform.PlatformEvent) callconv(.c) void {}

const Profile = struct {
    tmp: testing.TmpDir,
    directory: []u8,

    fn init() !Profile {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        // The platform's name for the store "cache_storage".
        const path = try std.fmt.allocPrint(testing.allocator, "profile/stores/{x}.sqlite", .{"cache_storage"});
        defer testing.allocator.free(path);
        try tmp.dir.createDirPath(testing.io, "profile/stores");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = path, .data = there_and_back });
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        return .{ .tmp = tmp, .directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" }) };
    }

    fn deinit(self: *Profile) void {
        testing.allocator.free(self.directory);
        self.tmp.cleanup();
    }
};

/// A record of the store. OWNED.
const Row = struct { key: []const u8, value: []const u8 };

const Session = struct {
    browser: *platform.BrowserPlatform,
    caches: store.Storage,
    sequence: storage.StorageSequence,

    /// `self` stays where it is until `end`. `platforms` is the platform's
    /// allocator.
    fn start(self: *Session, profile: *const Profile, platforms: std.mem.Allocator) !void {
        self.* = .{
            .browser = try platform.createBrowserPlatform(platforms, &.{ .profile_dir = platform.Str.from(profile.directory) }, .{ .context = null, .post = ignoreEvent }),
            .caches = .init(testing.allocator),
            .sequence = .init(testing.allocator),
        };
        try self.sequence.start();
        try self.caches.attachProfile(self.browser, &self.sequence);
        self.sequence.barrier();
    }

    fn end(self: *Session) void {
        self.sequence.deinit();
        self.caches.deinit();
        platform.destroyBrowserPlatform(self.browser);
    }

    fn open(self: *Session, name: []const u8) !u64 {
        return self.caches.openCache(self.browser, storage_key, name);
    }

    /// `(await caches.open(name)).put(path, new Response(body))`
    fn put(self: *Session, name: []const u8, comptime path: []const u8, body: []const u8) !void {
        const request: records.StoredRequest = .{ .url = @constCast(site ++ path), .method = @constCast("GET") };
        const response: records.StoredResponse = .{ .status = 200, .body = @constCast(body) };
        _ = try self.caches.batch(self.browser, try self.open(name), &.{.{ .kind = .put, .request = &request, .response = &response }});
    }

    /// How many entries `(await caches.open(name)).delete(path)` takes out.
    fn delete(self: *Session, name: []const u8, comptime path: []const u8) !usize {
        const request: records.StoredRequest = .{ .url = @constCast(site ++ path), .method = @constCast("GET") };
        return self.caches.batch(self.browser, try self.open(name), &.{.{ .kind = .delete, .request = &request }});
    }

    /// What `caches.match(path, { cacheName: name })` has: a body, or nothing.
    fn expect(self: *Session, name: []const u8, comptime path: []const u8, expected: ?[]const u8) !void {
        errdefer std.debug.print("in \"{s}\", at {s}\n", .{ name, path });
        const found = try self.caches.query(self.browser, testing.allocator, try self.open(name), .{ .url = site ++ path }, .{});
        defer records.freeEntries(testing.allocator, found);
        try testing.expectEqual(@as(usize, if (expected == null) 0 else 1), found.len);
        if (expected) |body| try testing.expectEqualStrings(body, found[0].response.body.?);
    }

    /// What `(await caches.open(name)).keys()` lists.
    fn expectPaths(self: *Session, name: []const u8, expected: []const []const u8) !void {
        errdefer std.debug.print("in \"{s}\"\n", .{name});
        const all = try self.caches.query(self.browser, testing.allocator, try self.open(name), null, .{});
        defer records.freeEntries(testing.allocator, all);
        try testing.expectEqual(expected.len, all.len);
        for (expected, all) |path, *entry| try testing.expectEqualStrings(path, entry.request.url[site.len..]);
    }

    // ---- the store itself, as an older version has it ----

    fn rows(self: *Session, arena: std.mem.Allocator) ![]Row {
        const kept = try platform.openStore(self.browser, platform.Str.from("cache_storage"), .{});
        defer platform.closeStore(kept);
        const transaction = try platform.beginTransaction(kept, .read);
        defer platform.abortTransaction(transaction);
        const cursor = try platform.openCursor(transaction, .all, .forward);
        defer platform.closeCursor(cursor);
        var list: std.ArrayListUnmanaged(Row) = .empty;
        while (try platform.cursorNext(cursor, arena)) |pair| try list.append(arena, .{ .key = pair.key.slice(), .value = pair.value.slice() });
        return list.items;
    }

    /// The entries that 0.1.0 has of the cache: it fails at one that it cannot
    /// read, whatever it was asked for.
    fn expectOlderHas(self: *Session, name: []const u8, expected: []const []const u8) !void {
        errdefer std.debug.print("0.1.0, in \"{s}\"\n", .{name});
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var paths: std.ArrayListUnmanaged([]const u8) = .empty;
        for (try self.rows(arena.allocator())) |row| {
            if (row.key[0] != older_entry or std.mem.readInt(u64, row.key[1..9], .big) != try self.open(name)) continue;
            try testing.expect(row.value[0] <= older_form);
            const entry = try records.decode(arena.allocator(), row.value, .read);
            try paths.append(arena.allocator(), entry.request.url[site.len..]);
        }
        try testing.expectEqualDeep(expected, @as([]const []const u8, paths.items));
    }

    /// 0.1.0's `put()`: of the entries that it sees those with the URL go, and the
    /// new one stands at the end, its body in its record.
    fn olderPut(self: *Session, name: []const u8, comptime path: []const u8, body: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const cache = try self.open(name);
        const entry: records.Entry = .{
            .request = .{ .url = @constCast(site ++ path), .method = @constCast("GET") },
            .response = .{ .status = 200, .body = @constCast(body) },
        };
        // Form 3 less the last three flags, the body, and the flags.
        const apart = try records.encode(a, &entry);
        var record: std.ArrayListUnmanaged(u8) = .empty;
        try record.append(a, older_form);
        try record.appendSlice(a, apart[1 .. apart.len - 3]);
        try record.appendSlice(a, &std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(body.len))));
        try record.appendSlice(a, body);
        try record.appendSlice(a, apart[apart.len - 3 ..]);

        const all = try self.rows(a);
        const kept = try platform.openStore(self.browser, platform.Str.from("cache_storage"), .{});
        defer platform.closeStore(kept);
        const transaction = try platform.beginTransaction(kept, .write);
        errdefer platform.abortTransaction(transaction);
        var next: u64 = 1;
        for (all) |row| switch (row.key[0]) {
            0x00 => next = std.mem.readInt(u64, row.value[0..8], .big),
            older_entry => if (std.mem.readInt(u64, row.key[1..9], .big) == cache) {
                if (row.value[0] > older_form) return error.StoreFailed;
                const held = try records.decode(a, row.value, .leave);
                if (std.mem.eql(u8, held.request.url, site ++ path)) try platform.storeDelete(transaction, platform.Bytes.from(row.key));
            },
            else => {},
        };
        var at: [17]u8 = undefined;
        at[0] = older_entry;
        std.mem.writeInt(u64, at[1..9], cache, .big);
        std.mem.writeInt(u64, at[9..17], next, .big);
        try platform.storePut(transaction, platform.Bytes.from(&at), platform.Bytes.from(record.items));
        try platform.storePut(transaction, platform.Bytes.from(&.{0x00}), platform.Bytes.from(&std.mem.toBytes(std.mem.nativeToBig(u64, next + 1))));
        try platform.commitTransaction(transaction);
    }

    /// 0.1.0's `caches.delete(name)`: the name goes, and the entries that it sees.
    fn olderDeletes(self: *Session, name: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const cache = try self.open(name);
        const all = try self.rows(arena.allocator());
        const kept = try platform.openStore(self.browser, platform.Str.from("cache_storage"), .{});
        defer platform.closeStore(kept);
        const transaction = try platform.beginTransaction(kept, .write);
        errdefer platform.abortTransaction(transaction);
        for (all) |row| {
            const its = switch (row.key[0]) {
                0x01 => std.mem.readInt(u64, row.value[0..8], .big) == cache,
                older_entry => std.mem.readInt(u64, row.key[1..9], .big) == cache,
                else => false,
            };
            if (its) try platform.storeDelete(transaction, platform.Bytes.from(row.key));
        }
        try platform.commitTransaction(transaction);
    }

    /// Whatever the store has of a cache is of one that has a name.
    fn expectNothingLost(self: *Session) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const all = try self.rows(arena.allocator());
        for (all) |row| {
            if (row.key[0] <= 0x01) continue;
            const cache = std.mem.readInt(u64, row.key[1..9], .big);
            errdefer std.debug.print("of cache {d}: {x}\n", .{ cache, row.key });
            for (all) |named| {
                if (named.key[0] == 0x01 and std.mem.readInt(u64, named.value[0..8], .big) == cache) break;
            } else return error.OfNoCache;
        }
    }
};

test "what an older version put, replaced and deleted in a cache that a newer one had indexed is as it left it (GitHub #1696)" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    for (0..2) |_| {
        try session.start(&profile, testing.allocator);
        defer session.end();
        for ([_][]const u8{ "left", "read" }) |name| {
            try session.expect(name, "/one", "one");
            try session.expect(name, "/later", "later");
            try session.expectPaths(name, &.{ "/one", "/later" });
        }
        try session.expect("changed", "/one", "one again");
        try session.expect("changed", "/two", null);
        try session.expectPaths("changed", &.{"/one"});
        // What the nightly itself had put, beside the older one's.
        try session.expect("added", "/one", "one");
        try session.expect("added", "/two", "two, by the nightly");
        try session.expectPaths("added", &.{ "/one", "/two" });
    }
    try session.start(&profile, testing.allocator);
    defer session.end();
    try session.put("changed", "/one", "one once more");
    try session.put("changed", "/two", "two again");
    try session.expect("changed", "/one", "one once more");
    try session.expectPaths("changed", &.{ "/one", "/two" });
    try testing.expectEqual(@as(usize, 1), try session.delete("changed", "/one"));
    try testing.expectEqual(@as(usize, 1), try session.delete("read", "/later"));
    try testing.expectEqual(@as(usize, 0), try session.delete("read", "/two"));
    try session.expectPaths("changed", &.{"/two"});
    try session.expectPaths("read", &.{"/one"});
}

test "an older version finds its own entries beside what this one has put, and none that it cannot read (GitHub #1697)" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    try session.start(&profile, testing.allocator);
    defer session.end();
    try session.put("left", "/new", "new");
    // In the place of the older one's.
    try session.put("left", "/one", "one of ours");
    try session.put("added", "/three", "three");
    try session.put("ours", "/one", "one of ours");
    try session.expectPaths("left", &.{ "/later", "/new", "/one" });
    try session.expectPaths("added", &.{ "/one", "/two", "/three" });
    try session.expectOlderHas("left", &.{"/later"});
    // The nightly's /two stood in its way.
    try session.expectOlderHas("added", &.{"/one"});
    try session.expectOlderHas("ours", &.{});
    try session.expect("changed", "/one", "one again");
    try session.expectOlderHas("changed", &.{"/one"});
}

test "what an older version puts for a URL takes the place of what this one had there" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile, testing.allocator);
        defer session.end();
        try session.put("left", "/both", "of the newer");
        try session.put("left", "/mine", "of the newer");
        try session.olderPut("left", "/both", "of the older");
    }
    for (0..2) |_| {
        try session.start(&profile, testing.allocator);
        defer session.end();
        try session.expect("left", "/both", "of the older");
        try session.expect("left", "/mine", "of the newer");
        try session.expectPaths("left", &.{ "/one", "/later", "/mine", "/both" });
    }
}

test "of a cache that an older version deleted nothing is left after the next start" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile, testing.allocator);
        defer session.end();
        // "gone", which the nightly had indexed, and "new", which it had made.
        try session.expectNothingLost();
        try session.put("ours", "/one", "one of ours");
        try session.put("left", "/new", "new");
        try session.olderDeletes("ours");
        try testing.expectError(error.OfNoCache, session.expectNothingLost());
    }
    try session.start(&profile, testing.allocator);
    defer session.end();
    try session.expectNothingLost();
    try session.expectPaths("left", &.{ "/one", "/later", "/new" });
}

test "a cache that nobody else changed costs one look more when a browser first asks it" {
    var profile = try Profile.init();
    defer profile.deinit();
    var session: Session = undefined;
    {
        try session.start(&profile, testing.allocator);
        defer session.end();
        try session.put("ours", "/one", "one of ours");
    }
    // The platform makes one thing for each transaction, and one for each walk.
    var made: testing.FailingAllocator = .init(testing.allocator, .{});
    try session.start(&profile, made.allocator());
    defer session.end();
    const cache = try session.open("ours");
    var looks: [3]usize = undefined;
    for (&looks) |*look| {
        const before = made.allocations;
        const found = try session.caches.query(session.browser, testing.allocator, cache, .{ .url = site ++ "/one" }, .{});
        defer records.freeEntries(testing.allocator, found);
        try testing.expectEqualStrings("one of ours", found[0].response.body.?);
        look.* = made.allocations - before;
    }
    try testing.expect(looks[0] <= looks[1] + 1);
    try testing.expectEqual(looks[1], looks[2]);
}
