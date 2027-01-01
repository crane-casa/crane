//! The files of a page's process are the browser's process's (GitHub #273, #691; src/storage/files/away.zig): two pages, each with a channel of
//! its own to one store of files, every message as bytes.

const std = @import("std");
const testing = std.testing;
const ipc = @import("ipc");
const platform = @import("platform");
const files = @import("storage").files;
const Work = files.calls.Work;

const site = "https://example.com https://example.com 0";

fn noEvent(_: ?*anyopaque, _: *const platform.PlatformEvent) callconv(.c) void {}

/// The browser's process, whose files are in memory.
const Home = struct {
    browser: *platform.BrowserPlatform,
    files: files.FileStore,

    fn start(self: *Home) !void {
        self.browser = try platform.createBrowserPlatform(testing.allocator, &.{}, .{ .context = null, .post = noEvent });
        self.files = .init(testing.allocator);
    }

    fn stop(self: *Home) void {
        self.files.deinit();
        platform.destroyBrowserPlatform(self.browser);
    }
};

/// A page's process, and what the browser has of it.
const Page = struct {
    far_end: *ipc.Channel,
    relay: *files.FileRelay,
    near_end: *ipc.Channel,
    channel: *files.FileChannel,
    threads: [2]std.Thread,
    runs: bool = true,

    fn start(self: *Page, home: *Home) !void {
        const ends = try platform.newPageChannelPair();
        self.runs = true;
        self.far_end = try .create(testing.allocator, ends[0], .browser);
        self.relay = try .create(testing.allocator, &home.files, home.browser, self.far_end);
        self.near_end = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.near_end);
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
        self.channel.destroy();
        self.near_end.release();
    }

    fn ask(self: *Page, work: Work) !files.FileChannel.Answered {
        return self.channel.askAndWait(site, &work);
    }

    fn done(self: *Page, work: Work) !void {
        var answer = try self.ask(work);
        defer answer.deinit();
        switch (answer.value) {
            .failure => |err| return err,
            else => |outcome| try testing.expect(outcome == .done),
        }
    }

    fn open(self: *Page, path: []const []const u8, keep: bool) !u64 {
        var answer = try self.ask(.{ .open_stream = .{ .path = path, .keep = keep } });
        defer answer.deinit();
        return answer.value.opened.open;
    }

    fn expect(self: *Page, path: []const []const u8, bytes: []const u8) !void {
        var state = try self.ask(.{ .state = path });
        defer state.deinit();
        try testing.expectEqual(bytes.len, state.value.state.size);
        var answer = try self.ask(.{ .read = .{ .path = path, .content = state.value.state.content, .change = 0, .offset = 0, .length = @intCast(bytes.len) } });
        defer answer.deinit();
        try testing.expect(std.mem.eql(u8, bytes, answer.value.bytes));
    }
};

const a_file: Work = .{ .child = .{ .path = &.{}, .name = "a", .kind = .file, .create = true } };

test "two pages' processes have one site's files: what one writes the other reads, however large it is" {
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

    try one.done(a_file);
    try one.done(.{ .child = .{ .path = &.{}, .name = "d", .kind = .directory, .create = true } });
    try other.done(.{ .child = .{ .path = &.{"d"}, .name = "b", .kind = .file, .create = true } });
    // Three pieces of a message, and some.
    const large = try testing.allocator.alloc(u8, 3 * ipc.asking.piece + 717);
    defer testing.allocator.free(large);
    for (large, 0..) |*byte, i| byte.* = @truncate(i *% 7 +% i / 253);
    const stream = try one.open(&.{"a"}, false);
    try one.done(.{ .write = .{ .open = stream, .offset = 0, .bytes = large } });
    try one.done(.{ .close = stream });
    try other.expect(&.{"a"}, large);
    var listed = try other.ask(.{ .children = .{ .path = &.{}, .after = null, .most = 10 } });
    defer listed.deinit();
    try testing.expectEqual(2, listed.value.children.len);
    try testing.expectEqualStrings("d", listed.value.children[1].name);
    try testing.expectEqual(.directory, listed.value.children[1].kind);
    try testing.expectError(error.NotFound, other.done(.{ .remove = .{ .path = &.{}, .name = "none", .recursive = false } }));
}

test "what a page's process has open when it ends is let go, and its file is as it was" {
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

    try one.done(a_file);
    const first = try one.open(&.{"a"}, false);
    try one.done(.{ .write = .{ .open = first, .offset = 0, .bytes = "never" } });
    const second = try one.open(&.{"a"}, false);
    try testing.expectError(error.Locked, other.done(.{ .remove = .{ .path = &.{}, .name = "a", .recursive = false } }));
    one.channel.letGo(second);
    try testing.expectError(error.Locked, other.done(.{ .remove = .{ .path = &.{}, .name = "a", .recursive = false } }));
    one.end();
    try other.expect(&.{"a"}, "");
    try testing.expectEqual(0, home.files.opens.count());
    try other.done(.{ .remove = .{ .path = &.{}, .name = "a", .recursive = false } });
}

test "a page's process that asks for an open file which it was not given, for a site that is none or by a name that no file has is ended" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    try other.done(a_file);
    const theirs = try other.open(&.{"a"}, false);
    try other.done(.{ .write = .{ .open = theirs, .offset = 0, .bytes = "theirs" } });

    const asked = [_]struct { []const u8, Work }{
        .{ site, .{ .write = .{ .open = theirs, .offset = 0, .bytes = "mine" } } },
        .{ site, .{ .close = theirs } },
        .{ "", a_file },
        .{ "null https://example.com 0", a_file },
        .{ "https://example.com\x00\x00", a_file },
        .{ site, .{ .child = .{ .path = &.{".."}, .name = "a", .kind = .file, .create = true } } },
        .{ site, .{ .child = .{ .path = &.{}, .name = "a/b", .kind = .file, .create = true } } },
        .{ site, .{ .remove = .{ .path = &.{}, .name = "", .recursive = true } } },
        .{ site, .{ .read = .{ .path = &.{"a"}, .content = 1, .change = 0, .offset = 0, .length = std.math.maxInt(u32) } } },
    };
    for (asked) |ask| {
        const key, const work = ask;
        var one: Page = undefined;
        try one.start(&home);
        defer one.end();
        try testing.expectError(error.StoreFailed, one.channel.askAndWait(key, &work));
        try testing.expectEqual(.malformed, one.far_end.ended.load(.acquire));
    }
    // One that it does not have it cannot let go either.
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    one.channel.letGo(theirs);
    try one.expect(&.{"a"}, "");
    try other.done(.{ .close = theirs });
    try one.expect(&.{"a"}, "theirs");
}

/// A page that is kept (`kept`), or shown, and whether it was asked.
const KeptPage = struct {
    kept: std.atomic.Value(bool) = .init(true),
    asked: std.atomic.Value(u32) = .init(0),
    holders: std.atomic.Value(u32) = .init(0),

    fn holder(self: *KeptPage) files.store.Holder {
        _ = self.holders.fetchAdd(1, .monotonic);
        return .{ .context = self, .contend = contend, .deinit = gone };
    }

    fn contend(context: *anyopaque, _: u64) files.store.Contention {
        const self: *KeptPage = @ptrCast(@alignCast(context));
        _ = self.asked.fetchAdd(1, .monotonic);
        return if (self.kept.load(.monotonic)) .breaks else .stays;
    }

    fn gone(context: *anyopaque) void {
        const self: *KeptPage = @ptrCast(@alignCast(context));
        _ = self.holders.fetchSub(1, .monotonic);
    }
};

test "who wants a file waits for the word of the process whose page has it, and has it where that page is given up or its process goes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    var page: KeptPage = .{};
    defer testing.expectEqual(0, page.holders.load(.monotonic)) catch @panic("a holder is left");
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();

    try one.done(a_file);
    const first = try one.open(&.{"a"}, false);
    one.channel.hold(first, page.holder());
    page.kept.store(false, .monotonic);
    try testing.expectError(error.Locked, other.done(.{ .remove = .{ .path = &.{}, .name = "a", .recursive = false } }));
    try testing.expectEqual(1, page.asked.load(.monotonic));
    page.kept.store(true, .monotonic);
    try other.done(.{ .remove = .{ .path = &.{}, .name = "a", .recursive = false } });
    try testing.expectEqual(2, page.asked.load(.monotonic));
    try testing.expectEqual(0, home.files.opens.count());
    try testing.expectError(error.NotFound, one.done(.{ .write = .{ .open = first, .offset = 0, .bytes = "x" } }));
}

test "each answer of a process is that of the one who was asked for first, and its end answers all" {
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    const store = &home.files;
    const Kept = struct {
        fn contend(_: *anyopaque, _: u64) files.store.Contention {
            return .asked;
        }
        fn gone(_: *anyopaque) void {}
    };
    const Wants = struct {
        waiter: files.store.Waiter = .{ .ready = ready },
        heard: ?bool = null,

        fn ready(waiter: *files.store.Waiter, is_free: bool) void {
            const self: *@This() = @fieldParentPtr("waiter", waiter);
            std.debug.assert(self.heard == null);
            self.heard = is_free;
        }
    };
    try store.getChild(home.browser, site, &.{}, "a", .file, true);
    var nobody: u8 = 0;
    var asking: files.store.Asking = .{ .holder = .{ .context = &nobody, .contend = Kept.contend, .deinit = Kept.gone } };
    defer asking.deinit(testing.allocator);
    const open = (try store.openStream(home.browser, site, &.{"a"}, false, &asking)).open;
    try testing.expectError(error.Locked, store.openHandle(home.browser, site, &.{"a"}, &asking));
    const in_way = asking.in_way.items;
    try testing.expectEqual(1, in_way.len);

    var wants: [4]Wants = @splat(.{});
    for (wants[0..2]) |*one| try testing.expectEqual(.asked, store.makeWay(in_way, &one.waiter));
    // Nobody waits for the third answer, and it is not the fourth's.
    try testing.expectEqual(.closed, store.makeWay(in_way, null));
    for (wants[2..]) |*one| try testing.expectEqual(.asked, store.makeWay(in_way, &one.waiter));
    const Said = struct {
        fn expect(all: *const [4]Wants, heard: [4]?bool) !void {
            for (all, heard) |*one, its| try testing.expectEqual(its, one.heard);
        }
    };
    store.contentionAnswered(open, false);
    try Said.expect(&wants, .{ false, null, null, null });
    store.contentionAnswered(open, false);
    store.contentionAnswered(open, false);
    try Said.expect(&wants, .{ false, false, null, null });
    store.holderGone(open);
    try Said.expect(&wants, .{ false, false, true, true });
    try testing.expectEqual(.free, store.makeWay(in_way, null));
    // An answer to nothing is nothing.
    store.contentionAnswered(open, true);
}

test "who waits for a file hears the answer of the page that has it, also where that page has let the file go before it answers" {
    var home: Home = undefined;
    try home.start();
    defer home.stop();
    const store = &home.files;
    const Page_ = struct {
        fn contend(_: *anyopaque, _: u64) files.store.Contention {
            return .asked;
        }
        fn gone(_: *anyopaque) void {}
    };
    const Wants = struct {
        waiter: files.store.Waiter = .{ .ready = ready },
        heard: ?bool = null,

        fn ready(waiter: *files.store.Waiter, is_free: bool) void {
            const self: *@This() = @fieldParentPtr("waiter", waiter);
            self.heard = is_free;
        }
    };
    try store.getChild(home.browser, site, &.{}, "a", .file, true);
    var nobody: u8 = 0;
    // The page is given up: its worker ends, and lets the file go, before the word of it comes. Or it is shown, and its script closes the file.
    for ([_]bool{ true, false }) |is_given_up| for ([_]bool{ false, true }) |has_written| {
        var asking: files.store.Asking = .{ .holder = .{ .context = &nobody, .contend = Page_.contend, .deinit = Page_.gone } };
        defer asking.deinit(testing.allocator);
        const open = (try store.openHandle(home.browser, site, &.{"a"}, &asking)).open;
        if (has_written) try store.write(open, 0, "text");
        try testing.expectError(error.Locked, store.openHandle(home.browser, site, &.{"a"}, &asking));
        var wants: Wants = .{};
        try testing.expectEqual(.asked, store.makeWay(asking.in_way.items, &wants.waiter));
        store.letGo(open);
        try testing.expectEqual(null, wants.heard);
        store.contentionAnswered(open, is_given_up);
        try testing.expectEqual(is_given_up, wants.heard);
        // And the file is free.
        store.letGo((try store.openHandle(home.browser, site, &.{"a"}, null)).open);
    };
}
