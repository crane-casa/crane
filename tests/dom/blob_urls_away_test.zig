//! Blob URLs of pages in processes of their own (src/dom/blob_urls_away.zig; GitHub #691): each process has its own part of the store, and reads the others' through the browser's process,
//! which runs in this program with two pages', each channel's end read on a thread of its own.

const std = @import("std");
const testing = std.testing;
const file = @import("file");
const ipc = @import("ipc");
const platform = @import("platform");
const away = @import("dom").blob_urls_away;

const allocator = testing.allocator;
const own_key = "https://a.test https://a.test 0";
const other_key = "https://b.test https://b.test 0";

const PageProcess = struct {
    store: file.BlobURLStore,
    ends: [2]*ipc.Channel,
    relay: *away.BlobURLRelay,
    channel: *away.BlobURLChannel,
    threads: [2]std.Thread,

    fn init(self: *PageProcess, index: *away.Index) !void {
        const streams = try platform.newPageChannelPair();
        self.store = .init(allocator);
        self.ends = .{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        self.relay = try .create(allocator, index, self.ends[0]);
        self.channel = try .create(allocator, self.ends[1]);
        self.channel.serve(&self.store);
        for (&self.threads, self.ends) |*thread, end| thread.* = try .spawn(.{}, ipc.Channel.run, .{end});
    }

    fn deinit(self: *PageProcess) void {
        self.ends[1].close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.store.deinit();
        self.channel.destroy();
        for (self.ends) |end| end.release();
    }

    /// The browser's process has done all that this one has said: nobody there hears this last word.
    fn settle(self: *PageProcess) !void {
        try testing.expectError(error.Refused, self.ends[1].call(.workers, "", allocator));
    }

    fn make(self: *PageProcess, bytes: []const u8) ![]u8 {
        const blob: *file.BlobData = try .init(allocator, bytes, "image/x");
        defer blob.deinit();
        const url = try self.store.createObjectURL(blob, own_key, self);
        errdefer allocator.free(url);
        try self.settle();
        return url;
    }

    /// `url` has these bytes, read from here; null: it is no URL.
    fn expect(self: *PageProcess, url: []const u8, expected: ?[]const u8) !void {
        const blob = self.store.resolve(url, .{ .environment = own_key });
        defer if (blob) |its| its.deinit();
        try testing.expectEqual(expected != null, blob != null);
        try testing.expectEqual(expected != null, self.store.hasEntry(url));
        if (blob) |its| try testing.expectEqualStrings(expected.?, its.memoryBytes().?);
    }
};

const Fixture = struct {
    index: away.Index,
    one: PageProcess,
    two: PageProcess,

    fn init(self: *Fixture) !void {
        self.index = .init(allocator);
        try self.one.init(&self.index);
        try self.two.init(&self.index);
    }

    fn deinit(self: *Fixture) void {
        self.one.deinit();
        self.two.deinit();
        self.index.deinit();
    }
};

test "a process reads another's blob URL, in its partition alone, and revokes it" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const url = try its.one.make("ink");
    defer allocator.free(url);
    try its.one.expect(url, "ink");
    try its.two.expect(url, "ink");
    const with_fragment = try std.mem.concat(allocator, u8, &.{ url, "#a/b" });
    defer allocator.free(with_fragment);
    try its.two.expect(with_fragment, "ink");
    try testing.expectEqual(null, its.two.store.resolve(url, .{ .environment = other_key }));
    const other_origin = try std.mem.replaceOwned(u8, allocator, url, "a.test", "b.test");
    defer allocator.free(other_origin);
    try its.two.expect(other_origin, null);
    try its.two.expect("blob:https://a.test/no-uuid-of-anyones", null);
    // (Longer than a message may be, by the origin that it says.)
    const endless = try std.mem.concat(allocator, u8, &.{ "blob:", &@as([70_000]u8, @splat('a')), "/", url[url.len - 36 ..] });
    defer allocator.free(endless);
    try its.two.expect(endless, null);
    its.two.store.revokeObjectURL(endless, own_key);

    // The entry is a parsed URL's from then on.
    const kept = its.two.store.capture(url).?;
    defer kept.release();
    its.two.store.revokeObjectURL(url, other_key);
    its.two.store.revokeObjectURL(with_fragment, own_key);
    try its.two.expect(url, "ink");
    its.two.store.revokeObjectURL(url, own_key);
    try its.two.expect(url, null);
    // Its own process hears it: the question is answered after that.
    try testing.expectEqual(null, its.two.store.capture(url));
    const data = try kept.read(allocator, .{ .environment = own_key });
    defer data.deinit(allocator);
    try testing.expectEqualStrings("ink", data.bytes);
    try testing.expectEqualStrings("image/x", data.content_type);
}

test "a blob longer than a message comes whole" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const long = try allocator.alloc(u8, (4 << 20) * 2 + 3);
    defer allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = @truncate(i / 7);
    const url = try its.one.make(long);
    defer allocator.free(url);
    const blob = its.two.store.resolve(url, .top_level_navigation).?;
    defer blob.deinit();
    try testing.expectEqualSlices(u8, long, blob.memoryBytes().?);
}

test "blob URLs go with their environment, and with their process" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var index: away.Index = .init(allocator);
    defer index.deinit();
    var two: PageProcess = undefined;
    try two.init(&index);
    defer two.deinit();
    const url = blk: {
        var one: PageProcess = undefined;
        try one.init(&index);
        defer one.deinit();
        const gone = try one.make("gone");
        defer allocator.free(gone);
        one.store.removeEntriesFor(&one);
        try one.settle();
        try two.expect(gone, null);
        const url = try one.make("ink");
        errdefer allocator.free(url);
        try two.expect(url, "ink");
        break :blk url;
    };
    defer allocator.free(url);
    try two.expect(url, null);
}
