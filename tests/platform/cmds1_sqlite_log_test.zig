//! kit/sqlite's write-ahead log keeps the room of what is written, not of what was ever written (docs/platform-protocol.md 6.6
//! `compactStore`; GitHub #1902): a commit that finds it large copies it into the store and cuts it to nothing, but for as long as a
//! transaction reads from it. What it has to say then, and what is in the store after it.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

const mb = 1 << 20;

/// A Browser's stores in a directory of their own, with one of them open.
const Fixture = struct {
    tmp: testing.TmpDir,
    profile: []u8,
    browser: *platform.BrowserPlatform,
    store: *platform.Store,
    block: []u8,

    fn start() !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        errdefer testing.allocator.free(profile);
        const browser = try open(profile);
        errdefer platform.destroyBrowserPlatform(browser);
        const block = try testing.allocator.alloc(u8, mb);
        @memset(block, 'x');
        errdefer testing.allocator.free(block);
        return .{ .tmp = tmp, .profile = profile, .browser = browser, .store = try platform.openStore(browser, .from("s"), .{}), .block = block };
    }

    fn open(profile: []const u8) !*platform.BrowserPlatform {
        return platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = .from(profile) }, .{ .context = null, .post = ignoreEvent });
    }

    fn stop(self: *Fixture) void {
        platform.destroyBrowserPlatform(self.browser);
        testing.allocator.free(self.block);
        testing.allocator.free(self.profile);
        self.tmp.cleanup();
    }

    fn write(self: *Fixture, key: []const u8, value: []const u8) !void {
        const writer = try platform.beginTransaction(self.store, .write);
        errdefer platform.abortTransaction(writer);
        try platform.storePut(writer, .from(key), .from(value));
        try platform.commitTransaction(writer);
    }

    /// 1 MB under the same key, `times` times, another one each time: SQLite writes no page that has what it had.
    fn writeAll(self: *Fixture, times: usize) !void {
        for (0..times) |i| {
            @memset(self.block, @intCast('a' + i % 26));
            try self.write("k", self.block);
        }
    }

    /// The log's megabytes, of the store "s" in `profile`.
    fn logged(self: *const Fixture) !u64 {
        const stat = self.tmp.dir.statFile(testing.io, "profile/stores/73.sqlite-wal", .{}) catch |err| return if (err == error.FileNotFound) 0 else err;
        return stat.size / mb;
    }

    fn expectRead(self: *Fixture, reader: *platform.StoreTransaction, key: []const u8, want: ?usize) !void {
        _ = self;
        const found = try platform.storeGet(reader, testing.allocator, .from(key));
        defer if (found) |bytes| testing.allocator.free(bytes);
        try testing.expectEqual(want, if (found) |bytes| bytes.len else null);
    }
};

test "commits one after another leave a small log" {
    var fx = try Fixture.start();
    defer fx.stop();
    try fx.writeAll(40);
    try testing.expect(try fx.logged() <= 8);
    try testing.expect(platform.compactStore(fx.browser, fx.store, .now));
    // One large commit too.
    const writer = try platform.beginTransaction(fx.store, .write);
    for (0..30) |i| {
        var key: [2]u8 = undefined;
        try platform.storePut(writer, .from(try std.fmt.bufPrint(&key, "{d}", .{i})), .from(fx.block));
    }
    try platform.commitTransaction(writer);
    try testing.expectEqual(0, try fx.logged());
}

test "a write that is taken back leaves no large log behind the next commit" {
    var fx = try Fixture.start();
    defer fx.stop();
    {
        const writer = try platform.beginTransaction(fx.store, .write);
        defer platform.abortTransaction(writer);
        for (0..30) |i| {
            var key: [2]u8 = undefined;
            try platform.storePut(writer, .from(try std.fmt.bufPrint(&key, "{d}", .{i})), .from(fx.block));
        }
    }
    try fx.write("k", "after");
    try testing.expect(try fx.logged() <= 8);
    const reader = try platform.beginTransaction(fx.store, .read);
    defer platform.abortTransaction(reader);
    try fx.expectRead(reader, "0", null);
    try fx.expectRead(reader, "k", 5);
}

test "a transaction that reads keeps the log, and sees what it saw before; the log goes when it ends" {
    var fx = try Fixture.start();
    defer fx.stop();
    try fx.write("k", "before");
    const reader = try platform.beginTransaction(fx.store, .read);
    {
        defer platform.abortTransaction(reader);
        try fx.expectRead(reader, "k", 6);
        try fx.writeAll(20);
        try testing.expect(try fx.logged() >= 20);
        try testing.expect(!platform.compactStore(fx.browser, fx.store, .now));
        try testing.expect(!platform.compactStore(fx.browser, fx.store, .wait));
        try fx.expectRead(reader, "k", 6);
    }
    try testing.expect(platform.compactStore(fx.browser, fx.store, .now));
    try testing.expectEqual(0, try fx.logged());
    const after = try platform.beginTransaction(fx.store, .read);
    defer platform.abortTransaction(after);
    try fx.expectRead(after, "k", mb);
}

test "the logs of a profile's stores are emptied, those of stores that nobody has opened too" {
    var fx = try Fixture.start();
    defer fx.stop();
    {
        const reader = try platform.beginTransaction(fx.store, .read);
        defer platform.abortTransaction(reader);
        try fx.expectRead(reader, "k", null);
        try fx.writeAll(20);
        inline for (.{ "73.sqlite", "73.sqlite-wal" }) |name| {
            try fx.tmp.dir.createDirPath(testing.io, "next/stores");
            try fx.tmp.dir.copyFile("profile/stores/" ++ name, fx.tmp.dir, "next/stores/" ++ name, testing.io, .{});
        }
    }
    const path = try std.fmt.allocPrint(testing.allocator, "{s}/next", .{std.fs.path.dirname(fx.profile).?});
    defer testing.allocator.free(path);
    const next = try Fixture.open(path);
    defer platform.destroyBrowserPlatform(next);
    try testing.expect((try fx.tmp.dir.statFile(testing.io, "next/stores/73.sqlite-wal", .{})).size > 20 * mb);
    try testing.expect(platform.compactStore(next, null, .now));
    try testing.expectEqual(0, (try fx.tmp.dir.statFile(testing.io, "next/stores/73.sqlite-wal", .{})).size);
    const reader = try platform.beginTransaction(try platform.openStore(next, .from("s"), .{}), .read);
    defer platform.abortTransaction(reader);
    try fx.expectRead(reader, "k", mb);
}

test "a store in memory has no log" {
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{}, .{ .context = null, .post = ignoreEvent });
    defer platform.destroyBrowserPlatform(browser);
    const store = try platform.openStore(browser, .from("s"), .{});
    defer platform.closeStore(store);
    try testing.expect(platform.compactStore(browser, store, .wait));
    try testing.expect(platform.compactStore(browser, null, .now));
}
