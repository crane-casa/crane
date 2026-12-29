//! A store on disk asks SQLite the same few things again and again: begin, put, get, delete, commit. SQLite compiles a statement's text into a program each time
//! that it is prepared, which is more work than the program does for a small value, so a connection keeps its usual ones. What a page brings from the network,
//! its cookies and what its script stores all go this way.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const instruction_count = @import("instruction_count");

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

/// A Browser's stores in a directory of their own, with one of them open.
const Fixture = struct {
    tmp: testing.TmpDir,
    browser: *platform.BrowserPlatform,
    store: *platform.Store,

    fn start() !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        defer testing.allocator.free(profile);
        const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = .from(profile) }, .{ .context = null, .post = ignoreEvent });
        errdefer platform.destroyBrowserPlatform(browser);
        return .{ .tmp = tmp, .browser = browser, .store = try platform.openStore(browser, .from("s"), .{}) };
    }

    fn stop(self: *Fixture) void {
        platform.destroyBrowserPlatform(self.browser);
        self.tmp.cleanup();
    }

    fn expect(self: *Fixture, key: []const u8, want: ?[]const u8) !void {
        const reader = try platform.beginTransaction(self.store, .read);
        defer platform.abortTransaction(reader);
        return expectIn(reader, key, want);
    }
};

fn expectIn(reader: *platform.StoreTransaction, key: []const u8, want: ?[]const u8) !void {
    const got = try platform.storeGet(reader, testing.allocator, .from(key));
    defer if (got) |bytes| testing.allocator.free(bytes);
    if (want) |bytes| try testing.expectEqualStrings(bytes, got orelse return error.NotThere) else try testing.expectEqual(null, got);
}

fn putFrom(writer: *platform.StoreTransaction, first: usize, count: usize) !void {
    var key: [16]u8 = undefined;
    for (first..first + count) |i| try platform.storePut(writer, .from(try std.fmt.bufPrint(&key, "key {d:0>6}", .{i})), .from("a small value"));
}

test "a put into a store does the put, and does not compile it again" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const writer = try platform.beginTransaction(fixture.store, .write);
    // The first compiles its statement; the second is there so that both have the store's pages in hand.
    const first = try instruction_count.of(putFrom, .{ writer, 0, 1 });
    const later = try instruction_count.of(putFrom, .{ writer, 1, 200 }) / 200;
    try platform.commitTransaction(writer);
    errdefer std.debug.print("{d} instructions for the first put, {d} for each later one\n", .{ first, later });
    try testing.expect(later * 2 < first);
    try fixture.expect("key 000200", "a small value");
}

test "a store's statements are ready for the next transaction, whatever became of the one before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const store = fixture.store;
    var number: [16]u8 = undefined;
    for (0..50) |i| {
        const writer = try platform.beginTransaction(store, .write);
        for ("abcd") |key| try platform.storePut(writer, .from(&.{key}), .from(try std.fmt.bufPrint(&number, "{d}", .{i})));
        try platform.storeDelete(writer, .from("d"));
        // Each third is taken back.
        if (i % 3 == 2) platform.abortTransaction(writer) else try platform.commitTransaction(writer);
        try fixture.expect("c", try std.fmt.bufPrint(&number, "{d}", .{if (i % 3 == 2) i - 1 else i}));
        try fixture.expect("d", null);
    }
    // A reader keeps what it sees while another connection writes.
    const reader = try platform.beginTransaction(store, .read);
    try expectIn(reader, "a", "49");
    const writer = try platform.beginTransaction(store, .write);
    try platform.storePut(writer, .from("a"), .from("new"));
    try testing.expectError(error.Conflict, platform.beginTransaction(store, .write));
    try platform.commitTransaction(writer);
    try expectIn(reader, "a", "49");
    platform.abortTransaction(reader);
    try fixture.expect("a", "new");
    // The store goes while its connections have their statements.
    platform.closeStore(store);
    try platform.deleteStore(fixture.browser, .from("s"));
}
