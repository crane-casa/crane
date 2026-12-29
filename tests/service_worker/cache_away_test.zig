//! The caches of a page's process are the browser's process's (GitHub #691; src/service_worker/cache/away.zig): two pages, each with a channel of its own to one Cache Storage, every message as
//! bytes.
const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const ipc = @import("ipc");
const platform = @import("platform");
const sw = @import("service_worker");
const cache = sw.cache;
const Storage = cache.store.Storage;
const BrowserScope = @import("runtime").BrowserScope;
const Work = cache.calls.Work;

const site = "https://example.com https://example.com 0";

fn noEvent(_: ?*anyopaque, _: *const platform.PlatformEvent) callconv(.c) void {}

/// The browser's process: its Cache Storage, in memory.
const Home = struct {
    browser: *platform.BrowserPlatform,
    caches: Storage,
    scope: BrowserScope,

    fn start(self: *Home) !void {
        self.scope = .init(testing.allocator);
        self.browser = try platform.createBrowserPlatform(testing.allocator, &.{}, .{ .context = null, .post = noEvent });
        self.caches = .init(testing.allocator);
    }

    fn stop(self: *Home) void {
        self.caches.deinit();
        platform.destroyBrowserPlatform(self.browser);
        self.scope.deinit();
    }
};

/// A page's process, and what the browser has of it.
const Page = struct {
    home: *Home,
    far_end: *ipc.Channel,
    relay: *cache.CacheRelay,
    near_end: *ipc.Channel,
    channel: *cache.CacheChannel,
    caches: Storage,
    threads: [2]std.Thread,
    runs: bool = true,

    fn start(self: *Page, home: *Home) !void {
        const ends = try platform.newPageChannelPair();
        self.home = home;
        self.runs = true;
        self.far_end = try .create(testing.allocator, ends[0], .browser);
        self.relay = try .create(testing.allocator, &home.scope, &home.caches, home.browser, self.far_end);
        self.near_end = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.near_end);
        self.caches = .init(testing.allocator);
        self.channel.serve(&self.caches);
        for (&self.threads, [_]*ipc.Channel{ self.far_end, self.near_end }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    /// The process goes, with all that it has.
    fn end(self: *Page) void {
        if (!self.runs) return;
        self.runs = false;
        self.near_end.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.far_end.release();
        self.caches.deinit();
        self.channel.destroy();
        self.near_end.release();
    }

    fn ask(self: *Page, work: Work) !cache.CacheChannel.Answered {
        return self.channel.askAndWait(site, &work);
    }

    /// What the Cache object that open() resolves with holds (api.zig `Call.take`).
    fn open(self: *Page, name: []const u8) !u64 {
        var answer = try self.ask(.{ .open = @constCast(name) });
        defer answer.deinit();
        try self.caches.retainOpened(answer.value.cache);
        return answer.value.cache;
    }

    fn put(self: *Page, id: u64, url: []const u8, body: []const u8) !void {
        var headers = [_]sw.cache.store.Header{ .{ .name = @constCast("X-Kept"), .value = @constCast("yes") }, .{ .name = @constCast("a"), .value = @constCast("") } };
        var operations = [_]cache.calls.Operation{.{
            .kind = .put,
            .request = .{ .url = @constCast(url), .method = @constCast("GET") },
            .response = .{ .body = @constCast(body), .status_message = @constCast("OK"), .headers = &headers },
        }};
        var answer = try self.ask(.{ .batch = .{ .cache = id, .operations = &operations } });
        defer answer.deinit();
        try testing.expectEqual(0, answer.value.removed);
    }

    fn expectBody(self: *Page, id: u64, url: []const u8, body: ?[]const u8) !void {
        var answer = try self.ask(.{ .query = .{ .cache = id, .request = .{ .url = @constCast(url), .method = @constCast("GET") }, .options = .{}, .bodies = .first } });
        defer answer.deinit();
        const entries = answer.value.entries;
        const expected = body orelse return testing.expectEqual(0, entries.len);
        try testing.expectEqual(1, entries.len);
        try testing.expect(std.mem.eql(u8, expected, entries[0].response.body.?));
    }

    fn expectNames(self: *Page, expected: []const []const u8) !void {
        var answer = try self.ask(.names);
        defer answer.deinit();
        try testing.expectEqual(expected.len, answer.value.names.len);
        for (expected, answer.value.names) |name, its| try testing.expectEqualStrings(name, its);
    }

    fn has(self: *Page, name: []const u8) !bool {
        var answer = try self.ask(.{ .has = @constCast(name) });
        defer answer.deinit();
        return answer.value.boolean;
    }
};

test "two pages' processes have one Cache Storage: what one puts there the other finds, however large it is" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();

    try testing.expect(!try other.has("v1"));
    const mine = try one.open("v1");
    try testing.expect(try other.has("v1"));
    const theirs = try other.open("v1");
    try testing.expectEqual(mine, theirs);
    try one.put(mine, "https://example.com/small", "small");
    // Three pieces of a message, and some.
    const large = try testing.allocator.alloc(u8, 3 * ipc.asking.piece + 717);
    defer testing.allocator.free(large);
    for (large, 0..) |*byte, i| byte.* = @truncate(i *% 7 +% i / 253);
    try one.put(mine, "https://example.com/large", large);
    try other.expectBody(theirs, "https://example.com/small", "small");
    try other.expectBody(theirs, "https://example.com/large", large);
    try other.expectBody(theirs, "https://example.com/none", null);
    try other.expectNames(&.{"v1"});
    // CacheStorage's match() finds it by the request alone.
    var found = try other.ask(.{ .match_storage = .{ .request = .{ .url = @constCast("https://example.com/small"), .method = @constCast("GET") }, .options = .{} } });
    defer found.deinit();
    try testing.expectEqualStrings("small", found.value.entries[0].response.body.?);
    try testing.expectEqualStrings("v1", found.value.entries[0].cache_name);
    // Nothing of it is in either page's process.
    try testing.expectEqual(1, one.caches.handles.count());
    one.caches.release(mine);
    try testing.expectEqual(0, one.caches.handles.count());
}

test "a cache that is deleted is there for the page that has it, and goes once that has let it go" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();

    // Opened twice, and both Cache objects are one hold's.
    const mine = try one.open("v1");
    try testing.expectEqual(mine, try one.open("v1"));
    try one.put(mine, "https://example.com/a", "kept");
    var deleted = try other.ask(.{ .delete_cache = @constCast("v1") });
    defer deleted.deinit();
    try testing.expect(deleted.value.boolean);
    try testing.expect(!try one.has("v1"));
    try one.expectBody(mine, "https://example.com/a", "kept");
    one.caches.release(mine);
    try one.expectBody(mine, "https://example.com/a", "kept");
    one.caches.release(mine);
    // (What is said first is heard first.)
    try testing.expect(!try one.has("v1"));
    try testing.expectEqual(0, home.caches.handles.count());

    // And one that a process had as it went.
    const last = try one.open("v2");
    try one.put(last, "https://example.com/a", "kept");
    var gone = try other.ask(.{ .delete_cache = @constCast("v2") });
    defer gone.deinit();
    try testing.expectEqual(1, home.caches.handles.count());
    one.end();
    try testing.expectEqual(0, home.caches.handles.count());
    try other.expectNames(&.{});
}

test "a page's process that asks for a cache which it was not given, or for a key that is none, is ended, and the others go on" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    const theirs = try other.open("private");
    try other.put(theirs, "https://example.com/a", "theirs");

    const query: Work = .{ .query = .{ .cache = theirs, .options = .{}, .bodies = .all } };
    const asked = [_]struct { []const u8, Work }{ .{ site, query }, .{ "", .names }, .{ "null https://example.com 0", .names }, .{ "https://example.com\x00\x00", .names } };
    for (asked) |ask| {
        const key, const work = ask;
        var one: Page = undefined;
        try one.start(&home);
        defer one.end();
        try testing.expectError(error.StoreFailed, one.channel.askAndWait(key, &work));
        try testing.expectEqual(.malformed, one.far_end.ended.load(.acquire));
    }
    // A hold that it does not have it cannot give back either.
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    one.channel.letGo(theirs, 1);
    try testing.expectError(error.StoreFailed, one.ask(.names));
    try other.expectBody(theirs, "https://example.com/a", "theirs");
}
