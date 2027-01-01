//! The localStorage of two pages in two processes (src/storage/away.zig; GitHub #691): one area, which the browser's process has. Both ends run in this program, each channel's end read
//! on a thread of its own, so that every message crosses as bytes.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const ipc = @import("ipc");
const platform = @import("platform");
const storage = @import("storage");
const UserAgentStorage = storage.UserAgentStorage;
const StorageKey = storage.StorageKey;

const allocator = testing.allocator;
const key: StorageKey = .initBorrowed("https://a.test", "https://a.test", false);
const other_key: StorageKey = .initBorrowed("https://b.test", "https://b.test", false);
const quota = 5 * 1024 * 1024;

/// What a page's process has, and the browser's for it.
const Page = struct {
    ends: [2]*ipc.Channel,
    relay: *storage.LocalStorageRelay,
    channel: *storage.LocalStorageChannel,
    storage: UserAgentStorage,
    areas: storage.CachedAreas,
    threads: [2]std.Thread,
    hearer: UserAgentStorage.Hearer,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: what it was told and its window has not come to yet.
    told: std.ArrayList(Told) = .empty,
    events: std.ArrayList(u8) = .empty,
    /// The last of its own writes that is back.
    back: u64 = 0,
    /// While it is there and not set, the page's process reads no word: its next one holds the thread that does.
    reads: ?*std.Io.Event = null,

    const Told = struct {
        arena: std.heap.ArenaAllocator,
        change: UserAgentStorage.Change,
    };

    fn init(self: *Page, browser: *UserAgentStorage) !void {
        const streams = try platform.newPageChannelPair();
        self.* = .{ .ends = undefined, .relay = undefined, .channel = undefined, .storage = .init(allocator), .areas = .init(allocator), .threads = undefined, .hearer = .{ .context = self, .changed = hear } };
        self.ends = .{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        self.relay = try .create(allocator, browser, self.ends[0]);
        self.channel = try .create(allocator, self.ends[1]);
        self.channel.serve(&self.storage);
        self.storage.hear(&self.hearer);
        self.areas.bind(&self.storage, null, &self.hearer);
        for (&self.threads, self.ends) |*thread, end| thread.* = try .spawn(.{}, ipc.Channel.run, .{end});
    }

    fn deinit(self: *Page) void {
        self.areas.deinit();
        self.ends[1].close();
        for (self.threads) |thread| thread.join();
        self.storage.stopHearing(&self.hearer);
        self.relay.destroy();
        self.channel.destroy();
        for (self.ends) |end| end.release();
        self.storage.deinit();
        for (self.told.items) |*one| one.arena.deinit();
        self.told.deinit(allocator);
        self.events.deinit(allocator);
    }

    fn hear(context: *anyopaque, change: *const UserAgentStorage.Change) void {
        const self: *Page = @ptrCast(@alignCast(context));
        if (self.reads) |event| event.waitUncancelable(testing.io);
        self.keep(change) catch @panic("no memory");
    }

    fn keep(self: *Page, change: *const UserAgentStorage.Change) !void {
        var arena: std.heap.ArenaAllocator = .init(allocator);
        var copy = change.*;
        inline for (.{ "key", "old_value", "new_value" }) |name| if (@field(change, name)) |text| {
            @field(copy, name) = try arena.allocator().dupe(u8, text);
        };
        copy.url = try arena.allocator().dupe(u8, change.url);
        copy.storage_key = .initBorrowed(try arena.allocator().dupe(u8, change.storage_key.origin), try arena.allocator().dupe(u8, change.storage_key.top_level_site), change.storage_key.has_cross_site_ancestor);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try self.told.append(allocator, .{ .arena = arena, .change = copy });
    }

    /// The window's next task, once there is one: what the page was told next. The number of its
    /// own write that is back, if it is that.
    fn runTask(self: *Page) !u64 {
        while (true) {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            const next = if (self.told.items.len == 0) null else self.told.orderedRemove(0);
            std.Io.Threaded.mutexUnlock(&self.mutex);
            var one = next orelse {
                if (self.ends[1].isOver()) return error.Over;
                clock.sleep(std.time.ns_per_ms / 4);
                continue;
            };
            defer one.arena.deinit();
            try self.areas.hear(&self.storage, &one.change);
            const its = one.change;
            if (its.written == 0 and !its.reload) try self.events.print(allocator, "{s}:{s}>{s} by {s};", .{ its.key orelse "*", its.old_value orelse "-", its.new_value orelse "-", its.url });
            if (its.written != 0) self.back = its.written;
            return its.written;
        }
    }

    /// Its tasks, until its last write is back.
    fn settle(self: *Page) !void {
        while (self.back != self.channel.last) _ = try self.runTask();
    }

    fn set(self: *Page, area: *storage.CachedArea, name: []const u8, value: []const u8) !void {
        try self.areas.set(area, self.areas.modeFor(area), name, value, quota, "https://a.test/one");
    }

    fn lastWords(self: *const Page) []const u8 {
        return self.events.items[self.events.items.len -| 200..];
    }

    fn hasTask(self: *Page) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.told.items.len != 0;
    }

    fn expectEvents(self: *Page, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, self.events.items);
        self.events.clearRetainingCapacity();
    }
};

const Fixture = struct {
    browser: UserAgentStorage,
    one: Page,
    two: Page,

    fn init(self: *Fixture) !void {
        self.browser = .init(allocator);
        self.browser.shared = true;
        try self.one.init(&self.browser);
        try self.two.init(&self.browser);
    }

    fn deinit(self: *Fixture) void {
        self.one.deinit();
        self.two.deinit();
        self.browser.deinit();
    }

    /// Both pages, which have heard of their own last writes, have what the browser has once they have heard all that it has said by now.
    fn expectOneArea(self: *Fixture, areas: [2]*storage.CachedArea) !void {
        for ([_]*Page{ &self.one, &self.two }) |page| {
            // (A call is answered behind what was said before it.)
            const behind = (try page.areas.acquire(&page.storage, .initBorrowed("https://nobody.test", "https://nobody.test", false))).?;
            page.areas.release(behind);
            while (page.hasTask()) _ = try page.runTask();
        }
        const kept = (try self.browser.localBottleLocked(key)).?;
        for (areas, [_][]const u8{ "first", "second" }) |area, whose| {
            errdefer for ([_]struct { []const u8, *const std.StringHashMap([]u8) }{ .{ "the browser", &kept.map }, .{ "the first page", &areas[0].map }, .{ "the second page", &areas[1].map } }) |one| {
                std.debug.print("{s} has", .{one[0]});
                var each = one[1].iterator();
                while (each.next()) |entry| std.debug.print(" {s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* });
                std.debug.print("\n", .{});
            };
            errdefer std.debug.print("the {s} page has something else; what was said to each page, the last words: {s} | {s}\n", .{ whose, self.one.lastWords(), self.two.lastWords() });
            try testing.expectEqual(kept.map.count(), area.map.count());
            var each = kept.map.iterator();
            while (each.next()) |entry| try testing.expectEqualStrings(entry.value_ptr.*, area.map.get(entry.key_ptr.*) orelse return error.NotThere);
        }
    }
};

test "what one page has written, the page of another process reads, and hears" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    try its.one.set(one, "a", "1");
    try its.one.set(one, "b", "2");
    // (Nothing has crossed before the task's end.)
    its.one.areas.checkpointAll();
    try its.one.settle();
    const two = (try its.two.areas.acquire(&its.two.storage, key)).?;
    defer its.two.areas.release(two);
    try testing.expectEqualStrings("1", two.map.get("a").?);
    try testing.expectEqualStrings("2", two.map.get("b").?);

    try its.two.set(two, "a", "3");
    try its.two.areas.remove(two, its.two.areas.modeFor(two), "b", "https://a.test/two");
    its.two.areas.checkpointAll();
    for (0..2) |_| _ = try its.one.runTask();
    try its.one.expectEvents("a:1>3 by https://a.test/one;b:2>- by https://a.test/two;");
    try testing.expectEqualStrings("3", one.map.get("a").?);
    try testing.expectEqual(1, one.map.count());
    try its.two.areas.clear(two, its.two.areas.modeFor(two), "");
    its.two.areas.checkpointAll();
    _ = try its.one.runTask();
    try its.one.expectEvents("*:->- by ;");
    try testing.expectEqual(0, one.map.count());
    // Who wrote hears nothing of it but that it is written.
    try its.two.settle();
    try its.two.expectEvents("");
}

test "two pages that write one name at the same time end with one value, the browser's last" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    const two = (try its.two.areas.acquire(&its.two.storage, key)).?;
    defer its.two.areas.release(two);
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..200) |_| {
        // Neither hears of the other before both have written.
        for ([_]*Page{ &its.one, &its.two }, [_]*storage.CachedArea{ one, two }) |page, area| for (0..random.uintLessThan(usize, 4)) |_| {
            var buffer: [8]u8 = undefined;
            const name = ([_][]const u8{ "a", "b", "c" })[random.uintLessThan(usize, 3)];
            switch (random.uintLessThan(u8, 8)) {
                0 => try page.areas.clear(area, page.areas.modeFor(area), ""),
                1 => try page.areas.remove(area, page.areas.modeFor(area), name, ""),
                else => try page.set(area, name, try std.fmt.bufPrint(&buffer, "{x}", .{random.int(u16)})),
            }
            if (random.boolean()) page.areas.checkpointAll();
        };
        for ([_]*Page{ &its.one, &its.two }) |page| page.areas.checkpointAll();
        if (random.boolean()) for ([_]*Page{ &its.one, &its.two }) |page| {
            if (page.hasTask()) {
                _ = try page.runTask();
            }
        };
    }
    for ([_]*Page{ &its.one, &its.two }) |page| try page.settle();
    try its.expectOneArea(.{ one, two });
}

test "a page that hears of its write after another one's has the other one's, for it came later" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    const two = (try its.two.areas.acquire(&its.two.storage, key)).?;
    defer its.two.areas.release(two);
    // The browser has taken what the first page wrote, and the thread that did it comes no further for a while. (What the second one writes is another thread's to take.)
    var held: Held = .{};
    its.one.relay.probe = .{ .context = &held, .applied = Held.applied };
    for ([_][]const u8{ "the first's", "the second's" }, [_]*Page{ &its.one, &its.two }, [_]*storage.CachedArea{ one, two }) |value, page, area| {
        try page.set(area, "a", value);
        page.areas.checkpointAll();
        if (page == &its.one) held.came.waitUncancelable(testing.io) else try page.settle();
    }
    held.goes.set(testing.io);
    try its.one.settle();
    try its.expectOneArea(.{ one, two });
    try testing.expectEqualStrings("the second's", one.map.get("a").?);
}

test "a page that reads nothing holds up nobody who writes, however much there is for it to hear" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    const two = (try its.two.areas.acquire(&its.two.storage, key)).?;
    defer its.two.areas.release(two);
    var reads: std.Io.Event = .unset;
    its.one.reads = &reads;
    {
        // (Also where the test fails: its channel ends with what it has read.)
        defer reads.set(testing.io);
        const text = try allocator.alloc(u8, 1 << 20);
        defer allocator.free(text);
        @memset(text, 'x');
        // It writes too, first, and has no word of that. Then 64 MB for it, far more than a stream holds: each word is queued with the area held, and nobody waits for it to go.
        var held: Held = .{};
        held.goes.set(testing.io);
        its.one.relay.probe = .{ .context = &held, .applied = Held.applied };
        try its.one.set(one, "a", "its own");
        its.one.areas.checkpointAll();
        held.came.waitUncancelable(testing.io);
        for (0..64) |i| {
            text[0] = '0' + @as(u8, @intCast(i));
            try its.two.set(two, "a", text);
            its.two.areas.checkpointAll();
            try its.two.settle();
        }
    }
    try its.one.settle();
    try its.expectOneArea(.{ one, two });
    try testing.expectEqual(1 << 20, one.map.get("a").?.len);
}

const Held = struct {
    came: std.Io.Event = .unset,
    goes: std.Io.Event = .unset,

    fn applied(context: *anyopaque) void {
        const self: *Held = @ptrCast(@alignCast(context));
        self.came.set(testing.io);
        self.goes.waitUncancelable(testing.io);
    }
};

test "a page hears the area that it asked to hear, and no other site's" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.two.channel.hear(key);
    try its.two.channel.hear(key);
    // (A call is answered behind what was said before it.)
    const heard = (try its.two.areas.acquire(&its.two.storage, .initBorrowed("https://c.test", "https://c.test", false))).?;
    defer its.two.areas.release(heard);
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    const other = (try its.one.areas.acquire(&its.one.storage, other_key)).?;
    defer its.one.areas.release(other);
    try its.one.set(other, "secret", "x");
    try its.one.set(one, "a", "1");
    its.one.areas.checkpointAll();
    _ = try its.two.runTask();
    try its.one.settle();
    try testing.expect(!its.two.hasTask());
    try its.two.expectEvents("a:->1 by https://a.test/one;");
}

test "what passes the quota of all pages together is not kept, and its page reads the area again" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const one = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(one);
    const two = (try its.two.areas.acquire(&its.two.storage, key)).?;
    defer its.two.areas.release(two);
    const half = try allocator.alloc(u8, 3 * 1024 * 1024);
    defer allocator.free(half);
    @memset(half, 'x');
    try its.one.set(one, "a", half);
    try testing.expectError(error.QuotaExceededError, its.one.set(one, "b", half));
    try its.two.set(two, "c", half);
    its.one.areas.checkpointAll();
    try its.one.settle();
    its.two.areas.checkpointAll();
    try its.two.settle();
    while (two.map.contains("c")) _ = try its.two.runTask();
    try testing.expectEqual(half.len, two.map.get("a").?.len);
    try testing.expect(!one.map.contains("c"));
}

test "a page's process that says what no such process says is cut off" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const area = (try its.one.areas.acquire(&its.one.storage, key)).?;
    defer its.one.areas.release(area);
    // No string of script's.
    try its.one.set(area, "\xFF", "");
    its.one.areas.checkpointAll();
    while (!its.one.ends[0].isOver()) clock.sleep(std.time.ns_per_ms / 4);
    try testing.expectEqual(ipc.End.malformed, its.one.ends[0].ended.load(.acquire));
    try testing.expectEqual(0, (try its.browser.localBottleLocked(key)).?.map.count());
}
