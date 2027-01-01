//! What a page's process saves (GitHub #691; src/html/downloads/away.zig): the browser's
//! process writes it, in the folder that its store names, and says no more of it than that
//! it could.

const std = @import("std");
const testing = std.testing;
const downloads = @import("html").downloads;
const network = @import("fetch").network;
const ipc = @import("ipc");
const platform = @import("platform");
const Keeper = downloads.Keeper;
const Store = downloads.Store;

const client: Store.Client = @splat('c');
const guids = [_]*const [36]u8{ "9c6b9d6e-7a3e-4c55-8a5e-0d3b2f7a1c01", "9c6b9d6e-7a3e-4c55-8a5e-0d3b2f7a1c02", "9c6b9d6e-7a3e-4c55-8a5e-0d3b2f7a1c03" };

/// The two processes' ends, each read by a thread of its own, and a folder.
const Two = struct {
    tmp: std.testing.TmpDir,
    folder: [:0]u8,
    kept: Store,
    browser: *ipc.Channel,
    /// It has nothing on its way: what comes over it is for tests/devtools/procs691_downloads_test.zig.
    context: network.NetworkContext,
    requests: *network.NetworkRelay,
    relay: *downloads.DownloadRelay,
    page: *ipc.Channel,
    channel: *downloads.DownloadChannel,
    away: Store,
    threads: [2]std.Thread = undefined,
    page_is_there: bool = true,

    fn start(self: *Two) !void {
        self.tmp = testing.tmpDir(.{ .iterate = true });
        self.folder = try self.tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        const ends = try platform.newPageChannelPair();
        self.kept = .init(testing.allocator);
        self.away = .init(testing.allocator);
        self.browser = try .create(testing.allocator, ends[0], .browser);
        self.context = .init(testing.allocator);
        self.requests = try .create(&self.context, null, self.browser);
        self.relay = try .create(testing.allocator, &self.kept, self.requests, self.browser);
        self.page = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.page);
        self.away.away = self.channel;
        self.page_is_there = true;
        for (&self.threads, [_]*ipc.Channel{ self.browser, self.page }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    /// The page's process goes, wherever it stands.
    fn pageGoes(self: *Two) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.requests.destroy();
        self.page_is_there = false;
    }

    fn stop(self: *Two) void {
        if (self.page_is_there) self.pageGoes();
        self.browser.release();
        self.context.deinit();
        self.channel.destroy();
        self.page.release();
        self.away.deinit();
        self.kept.deinit();
        testing.allocator.free(self.folder);
        self.tmp.cleanup();
    }

    fn open(self: *Two, which: usize, name: []const u8) !Keeper {
        return .open(testing.allocator, &self.away, guids[which], name);
    }

    /// The names in the folder, in their order, each behind a space.
    fn expectNames(self: *Two, expected: []const u8) !void {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var names: std.ArrayList([]const u8) = .empty;
        var entries = self.tmp.dir.iterate();
        while (try entries.next(testing.io)) |entry| try names.append(arena, try arena.dupe(u8, entry.name));
        std.mem.sort([]const u8, names.items, {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lessThan);
        var all: std.ArrayList(u8) = .empty;
        for (names.items) |name| try all.print(arena, " {s}", .{name});
        try testing.expectEqualStrings(expected, all.items);
    }

    fn expectFile(self: *Two, name: []const u8, expected: []const u8) !void {
        const bytes = try self.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .unlimited);
        defer testing.allocator.free(bytes);
        try testing.expectEqualSlices(u8, expected, bytes);
    }
};

test "a page's process says the bytes, and the browser's writes the file and has its path" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    // Nobody has a folder yet.
    try testing.expectError(error.NotKept, two.open(0, "report.txt"));
    try two.kept.ask(.allow, two.folder, client);
    // Longer than one message says at once.
    const long = try testing.allocator.alloc(u8, (5 << 20) + 3);
    defer testing.allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = @truncate(i *% 7);
    var one = try two.open(0, "report.txt");
    var other = try two.open(1, "other.txt");
    try one.append(long);
    try other.append("two");
    try one.append(" and more");
    try two.expectNames(" other.txt.crdownload report.txt.crdownload");
    try testing.expectEqual(null, two.relay.takePath(guids[0]));
    // Its path is the browser's to know.
    try testing.expectEqual(null, try one.finish());
    other.discard();
    // What was said first is done first: this one's answer is behind that.
    try testing.expectEqual(null, try finished(try two.open(2, "last.txt")));
    try two.expectNames(" last.txt report.txt");
    const whole = try std.mem.concat(testing.allocator, u8, &.{ long, " and more" });
    defer testing.allocator.free(whole);
    try two.expectFile("report.txt", whole);
    // The rest of a body that is no transfer's stays the page's.
    var third = try two.open(1, "third.txt");
    try testing.expectEqual(null, third.carry(1, 0));
    third.discard();
    two.pageGoes();
}

fn finished(keeper: Keeper) !?[]u8 {
    var one = keeper;
    return one.finish();
}

test "the browser's own folder has its limits for every page's process, and what was not finished when one goes is gone" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var two: Two = undefined;
    try two.start();
    defer two.stop();
    try two.kept.setOwn(.{ .folder = two.folder, .max_files = 2, .max_bytes = 10 }, null);
    var first = try two.open(0, "a.txt");
    try first.append("12345678");
    var second = try two.open(1, "b.txt");
    try testing.expectError(error.TooMuch, second.append("123"));
    try testing.expectError(error.TooMany, two.open(2, "c.txt"));
    second.discard();
    second = try two.open(2, "c.txt");
    try second.append("12");
    try testing.expectEqual(null, try first.finish());
    two.pageGoes();
    try two.expectNames(" a.txt");
    // And it counts no more.
    try testing.expectEqual(1, two.kept.files);
    try testing.expectEqual(8, two.kept.bytes);
}

test "a name that is no file's in the folder ends the page's process that says it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for ([_][]const u8{ "../up.txt", "a/b", "", ".hidden", "..", "nul\x00.txt", "a\\b.txt" }) |name| {
        var two: Two = undefined;
        try two.start();
        defer two.stop();
        try two.kept.ask(.allow, two.folder, client);
        try testing.expectError(error.Io, two.open(0, name));
        try testing.expect(two.browser.isOver());
        try two.expectNames("");
    }
    for ([_][]const u8{ "report.txt", "Bericht über alles (1).tar.gz", "_" }) |name| try testing.expect(downloads.file_name.isSuitable(name));
}
