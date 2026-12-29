//! A page finds its caches again after its host has become a public suffix, or
//! has stopped being one (GitHub #1628; tests/storage/nightly1_older_names_test.zig
//! says how a list of public suffixes comes into it, and has the other stores').

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const storage = @import("storage");
const Storage = @import("service_worker").cache.store.Storage;

const without_rule = "https://shop.abyme.dev https://abyme.dev 0";
const with_rule = "https://shop.abyme.dev https://shop.abyme.dev 0";
const widget_in_both = "https://widget.example https://abyme.dev 1";
const widget_in_shop = "https://widget.example https://shop.abyme.dev 1";

fn ignoreEvent(_: ?*anyopaque, _: *const platform.PlatformEvent) callconv(.c) void {}

const Session = struct {
    browser: *platform.BrowserPlatform,
    caches: Storage,
    sequence: storage.StorageSequence,

    /// `self` stays where it is until `end`.
    fn start(self: *Session, directory: []const u8) !void {
        return self.startWith(directory, testing.allocator, testing.allocator);
    }

    /// `platforms` is the platform's allocator, and `caches` that of the caches.
    fn startWith(self: *Session, directory: []const u8, platforms: std.mem.Allocator, caches: std.mem.Allocator) !void {
        self.* = .{
            .browser = try platform.createBrowserPlatform(platforms, &.{ .profile_dir = platform.Str.from(directory) }, .{ .context = null, .post = ignoreEvent }),
            .caches = .init(caches),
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

    /// What `caches.keys()` tells a page of `key`.
    fn expectNames(self: *Session, key: []const u8, expected: []const []const u8) !void {
        const names = try self.caches.cacheNames(self.browser, testing.allocator, key);
        defer {
            for (names) |name| testing.allocator.free(name);
            testing.allocator.free(names);
        }
        try testing.expectEqualDeep(expected, @as([]const []const u8, names));
    }
};

fn profilePath(tmp: *testing.TmpDir) ![]u8 {
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    return std.fs.path.join(testing.allocator, &.{ base, "profile" });
}

test "a page's caches are found again, new ones are with them, and the version before finds them all" {
    for ([_][2][]const u8{ .{ without_rule, with_rule }, .{ with_rule, without_rule } }) |keys| {
        const before, const after = keys;
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const directory = try profilePath(&tmp);
        defer testing.allocator.free(directory);
        var session: Session = undefined;
        const first = first: {
            try session.start(directory);
            defer session.end();
            break :first try session.caches.openCache(session.browser, before, "v1");
        };
        {
            try session.start(directory);
            defer session.end();
            const caches = &session.caches;
            const browser = session.browser;
            try testing.expect(!try caches.hasCache(browser, after, "v2"));
            try testing.expect(try caches.hasCache(browser, after, "v1"));
            // The one that is there, not a new one.
            try testing.expectEqual(first, try caches.openCache(browser, after, "v1"));
            _ = try caches.openCache(browser, after, "v2");
            _ = try caches.openCache(browser, after, "v3");
            try testing.expect(try caches.deleteCache(browser, after, "v3"));
            try session.expectNames(after, &.{ "v1", "v2" });
        }
        // --rollback.
        {
            try session.start(directory);
            defer session.end();
            try session.expectNames(before, &.{ "v1", "v2" });
        }
        // Clear-Site-Data.
        {
            try session.start(directory);
            defer session.end();
            session.caches.clear(session.browser, after, false);
            session.sequence.barrier();
            try session.expectNames(after, &.{});
        }
        try session.start(directory);
        defer session.end();
        try session.expectNames(before, &.{});
    }
}

test "the caches of a page inside another site's page are those of the site that the list gives" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try profilePath(&tmp);
    defer testing.allocator.free(directory);
    var session: Session = undefined;
    {
        try session.start(directory);
        defer session.end();
        _ = try session.caches.openCache(session.browser, widget_in_both, "seen in both");
    }
    try session.start(directory);
    defer session.end();
    try session.expectNames(widget_in_shop, &.{});
    _ = try session.caches.openCache(session.browser, widget_in_shop, "seen in the shop");
    try session.expectNames(widget_in_shop, &.{"seen in the shop"});
    try session.expectNames(widget_in_both, &.{"seen in both"});
}

/// What the platform made while a page of `key`, which has no caches, asked for
/// their names and for one of them: one thing for each transaction, and one for
/// each walk over the store.
fn asksOf(session: *Session, made: *const testing.FailingAllocator, key: []const u8) !usize {
    const start = made.allocations;
    try session.expectNames(key, &.{});
    try testing.expect(!try session.caches.hasCache(session.browser, key, "v1"));
    return made.allocations - start;
}

test "a page that has no caches asks the store once, however many names it could have had" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try profilePath(&tmp);
    defer testing.allocator.free(directory);
    var session: Session = undefined;
    {
        try session.start(directory);
        defer session.end();
        _ = try session.caches.openCache(session.browser, with_rule, "v1");
    }
    var made: testing.FailingAllocator = .init(testing.allocator, .{});
    try session.startWith(directory, made.allocator(), testing.allocator);
    defer session.end();
    _ = try asksOf(&session, &made, widget_in_shop);
    // Inside another site's page it has one name, and three more in its own.
    const one = try asksOf(&session, &made, "https://www.books.example.co.uk https://shop.abyme.dev 1");
    const four = try asksOf(&session, &made, "https://www.books.example.co.uk https://example.co.uk 0");
    try testing.expectEqual(one, four);
}

test "what a look says of a page that has no caches is known for its next question" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try profilePath(&tmp);
    defer testing.allocator.free(directory);
    var made: testing.FailingAllocator = .init(testing.allocator, .{});
    var session: Session = undefined;
    try session.startWith(directory, testing.allocator, made.allocator());
    defer session.end();
    // What the caches make for a second question. With one name, inside another
    // site's page, there is nothing to look for.
    var second: [2]usize = undefined;
    for ([_][]const u8{ "https://www.books.example.co.uk https://shop.abyme.dev 1", "https://www.books.example.co.uk https://example.co.uk 0" }, &second) |key, *count| {
        try testing.expect(!try session.caches.hasCache(session.browser, key, "v1"));
        const before = made.allocations;
        try testing.expect(!try session.caches.hasCache(session.browser, key, "v1"));
        count.* = made.allocations - before;
    }
    try testing.expectEqual(second[0], second[1]);
    // And what it puts then is under its own name.
    const kept = "https://www.books.example.co.uk https://example.co.uk 0";
    _ = try session.caches.openCache(session.browser, kept, "v1");
    try session.expectNames(kept, &.{"v1"});
}
