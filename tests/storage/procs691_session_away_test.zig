//! A tab's session storage in the browser's process (GitHub #2558; src/storage/session_away.zig): every change of a page is there as the page has made it, in its order, and
//! no more than a site may have; a tab that a page has opened has a copy; and nothing is left of a tab that has closed.

const std = @import("std");
const testing = std.testing;
const storage = @import("storage");
const ipc = @import("ipc");
const platform = @import("platform");

const key: storage.StorageKey = .initBorrowed("https://a.test", "https://a.test", false);
const framed: storage.StorageKey = .initBorrowed("https://a.test", "https://b.test", true);

/// The two processes' ends, each read by a thread of its own.
const Two = struct {
    browser: *ipc.Channel,
    relay: *storage.SessionStorageRelay,
    page: *ipc.Channel,
    channel: *storage.SessionStorageChannel,
    threads: [2]std.Thread = undefined,

    fn start(self: *Two) !void {
        const ends = try platform.newPageChannelPair();
        self.browser = try .create(testing.allocator, ends[0], .browser);
        self.relay = try .create(testing.allocator, self.browser);
        self.page = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.page);
        for (&self.threads, [_]*ipc.Channel{ self.browser, self.page }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    fn stop(self: *Two) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.browser.release();
        self.channel.destroy();
        self.page.release();
    }

    /// The shed of the tab `tab`. `asks`: it stands in for one whose page has gone.
    fn shed(self: *Two, tab: u64, asks: bool) storage.StorageShed {
        var its = storage.initTraversableStorageShed(testing.allocator);
        its.away = self.channel;
        its.tab = tab;
        its.asks = asks;
        return its;
    }

    /// Whatever the page has said is heard, as it asks for something behind it.
    fn heard(self: *Two) !void {
        var nothing: std.StringHashMap([]u8) = .init(testing.allocator);
        defer nothing.deinit();
        try self.channel.load(std.math.maxInt(u64), key, &nothing, testing.allocator);
        try testing.expectEqual(0, nothing.count());
    }

    /// What a tab that stands in for `tab` reads there.
    fn expect(self: *Two, tab: u64, of: storage.StorageKey, name: []const u8, value: ?[]const u8) !void {
        var its = self.shed(tab, true);
        defer its.deinit();
        const has = (try storage.obtainSessionStorageBottleMap(&its, of, .sessionStorage)).?.get(name);
        if (value) |wanted| try testing.expectEqualStrings(wanted, has orelse return error.Nothing) else try testing.expectEqual(null, has);
    }
};

test "each change of a page is in the browser's process, in its order, for its tab and its site alone" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var shed = two.shed(1, false);
    defer shed.deinit();
    const area = (try storage.obtainSessionStorageBottleMap(&shed, key, .sessionStorage)).?;
    const below = (try storage.obtainSessionStorageBottleMap(&shed, framed, .sessionStorage)).?;
    for ([_][2][]const u8{ .{ "one", "1" }, .{ "two", "2" }, .{ "one", "once more" }, .{ "", "\xed\xa0\x80" } }) |pair| try area.set(pair[0], pair[1]);
    try testing.expect(area.delete("two"));
    try testing.expect(!area.delete("two"));
    try below.set("one", "the frame's");
    for ([_]struct { storage.StorageKey, []const u8, ?[]const u8 }{ .{ key, "one", "once more" }, .{ key, "two", null }, .{ key, "", "\xed\xa0\x80" }, .{ framed, "one", "the frame's" }, .{ framed, "", null } }) |case| {
        try two.expect(1, case[0], case[1], case[2]);
        try two.expect(2, case[0], case[1], null);
    }
    // What had nothing is not said to have nothing now; what had something is.
    const said = two.page.sent.load(.monotonic);
    area.clear();
    area.clear();
    try testing.expectEqual(said + 1, two.page.sent.load(.monotonic));
    try testing.expect(shed.clearSessionArea(framed));
    try two.expect(1, key, "one", null);
    try two.expect(1, framed, "one", null);
}

test "a tab that a page has opened has a copy, also of what no page of this process has asked for yet, and nothing is left of one that has closed" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    {
        var before = two.shed(1, false);
        defer before.deinit();
        for ([_]storage.StorageKey{ key, framed }) |of| try (try storage.obtainSessionStorageBottleMap(&before, of, .sessionStorage)).?.set("one", "1");
    }
    // The tab's next page has read one of the two areas as it opens another tab.
    var opener = two.shed(1, true);
    defer opener.deinit();
    const area = (try storage.obtainSessionStorageBottleMap(&opener, key, .sessionStorage)).?;
    var opened = two.shed(2, false);
    defer opened.deinit();
    try storage.cloneSessionStorage(&opener, &opened);
    const copy = (try storage.obtainSessionStorageBottleMap(&opened, key, .sessionStorage)).?;
    try testing.expectEqualStrings("1", copy.get("one").?);
    try testing.expectEqualStrings("1", (try storage.obtainSessionStorageBottleMap(&opened, framed, .sessionStorage)).?.get("one").?);
    try copy.set("one", "2");
    try area.set("more", "3");
    try two.expect(1, key, "one", "1");
    try two.expect(2, key, "one", "2");
    try two.expect(2, key, "more", null);
    try testing.expectEqual(2, two.relay.held().tabs);
    for ([_]u64{ 1, 2 }) |tab| two.relay.forget(tab);
    try testing.expectEqualDeep(@TypeOf(two.relay.held()){ .tabs = 0, .bytes = 0 }, two.relay.held());
}

test "the browser's process holds no more of a tab than its sites may have there, however much a page writes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    var shed = two.shed(1, false);
    defer shed.deinit();
    const area = (try storage.obtainSessionStorageBottleMap(&shed, key, .sessionStorage)).?;
    const text = try testing.allocator.alloc(u8, 4 << 20);
    defer testing.allocator.free(text);
    @memset(text, 'x');
    for (0..200) |i| {
        text[0] = 'a' + @as(u8, @intCast(i % 26));
        try area.set("one", text);
    }
    try two.heard();
    try testing.expectEqual(text.len + 3, two.relay.held().bytes);
    // (A page has an error for the second one, and says nothing of it: this is a process that lies.)
    try area.set("two", text);
    try two.heard();
    try testing.expectEqual(text.len + 3, two.relay.held().bytes);
    try two.expect(1, key, "one", text);
    try two.expect(1, key, "two", null);
}
