//! The lock managers of pages in processes of their own (src/html/web_locks/away.zig; GitHub #691): locks and queues are the browser's, whichever process asks. The browser's process and two
//! pages' run in this program, each channel's end read on a thread of its own.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const ipc = @import("ipc");
const platform = @import("platform");
const web_locks = @import("html").web_locks;
const Registry = web_locks.Registry;
const Client = web_locks.Client;
const Event = web_locks.Event;

const allocator = testing.allocator;
const origin = "https://a.test";

/// An environment's event loop: what the lock task queue posted to it.
const Mailbox = struct {
    mutex: std.Io.Mutex = .init,
    events: std.ArrayList(Event) = .empty,
    /// Its page is in the back/forward cache, and goes for one that wants its lock.
    is_kept: std.atomic.Value(bool) = .init(false),

    fn deinit(self: *Mailbox) void {
        self.events.deinit(allocator);
    }

    fn delivery(self: *Mailbox) web_locks.Delivery {
        return .{ .ctx = self, .post = post, .deinit = forget, .contention = contention };
    }

    fn post(ctx: *anyopaque, event: Event) void {
        const self: *Mailbox = @ptrCast(@alignCast(ctx));
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.events.append(allocator, event) catch @panic("no memory");
    }

    fn contention(ctx: *anyopaque, _: []const u8) web_locks.Contention {
        const self: *Mailbox = @ptrCast(@alignCast(ctx));
        return if (self.is_kept.load(.acquire)) .breaks else .stays;
    }

    fn forget(_: *anyopaque) void {}

    fn next(self: *Mailbox) ?Event {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return if (self.events.items.len == 0) null else self.events.orderedRemove(0);
    }

    /// The next event is this one.
    fn expect(self: *Mailbox, kind: web_locks.EventKind, id: u64) !void {
        while (true) {
            if (self.next()) |event| return testing.expectEqual(Event{ .kind = kind, .id = id }, event);
            clock.sleep(std.time.ns_per_ms / 4);
        }
    }
};

const PageProcess = struct {
    registry: Registry,
    ends: [2]*ipc.Channel,
    relay: *web_locks.LockRelay,
    channel: *web_locks.LockChannel,
    threads: [2]std.Thread,
    mailbox: Mailbox,
    client: *Client,

    fn init(self: *PageProcess, browser: *Registry) !void {
        const streams = try platform.newPageChannelPair();
        self.registry = .init(allocator);
        self.ends = .{ try .create(allocator, streams[0], .browser), try .create(allocator, streams[1], .page) };
        self.relay = try .create(allocator, browser, self.ends[0]);
        self.channel = try .create(allocator, self.ends[1]);
        self.channel.serve(&self.registry);
        for (&self.threads, self.ends) |*thread, end| thread.* = try .spawn(.{}, ipc.Channel.run, .{end});
        self.mailbox = .{};
        self.client = try self.registry.register(self, self, origin, null, self.mailbox.delivery());
    }

    /// Its process ends: nothing more is said.
    fn deinit(self: *PageProcess) void {
        self.ends[1].close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.channel.destroy();
        for (self.ends) |end| end.release();
        self.registry.deinit();
        self.mailbox.deinit();
    }

    fn request(self: *PageProcess, options: web_locks.RequestOptions) !u64 {
        return self.registry.request(self.client, "res", options);
    }

    /// How many locks and requests a query sees, from here.
    fn expectState(self: *PageProcess, held: usize, pending: usize) !void {
        var state = try self.registry.snapshot(self.client, allocator);
        defer state.deinit(allocator);
        try testing.expectEqual(held, state.held.len);
        try testing.expectEqual(pending, state.pending.len);
    }

    /// The browser's process has done all that this one has said: nobody there hears this last word.
    fn settle(self: *PageProcess) !void {
        try testing.expectError(error.Refused, self.ends[1].call(.workers, "", allocator));
    }
};

const Fixture = struct {
    browser: Registry,
    one: PageProcess,
    two: PageProcess,

    fn init(self: *Fixture) !void {
        self.browser = .init(allocator);
        try self.one.init(&self.browser);
        try self.two.init(&self.browser);
    }

    fn deinit(self: *Fixture) void {
        self.one.deinit();
        self.two.deinit();
        self.browser.deinit();
    }
};

test "a lock is held by one page at a time, in whichever process, and a query sees them all" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const first = try its.one.request(.{});
    try its.one.mailbox.expect(.granted, first);
    const second = try its.two.request(.{});
    try its.two.expectState(1, 1);
    try testing.expectEqual(null, its.two.mailbox.next());
    var state = try its.two.registry.snapshot(its.two.client, allocator);
    defer state.deinit(allocator);
    try testing.expectEqualStrings("res", state.held[0].name);
    try testing.expectEqualSlices(u8, &its.one.client.id, &state.held[0].client_id);
    try testing.expectEqualSlices(u8, &its.two.client.id, &state.pending[0].client_id);
    its.one.registry.release(first);
    try its.two.mailbox.expect(.granted, second);

    // ifAvailable is not; a steal takes it.
    const third = try its.one.request(.{ .if_available = true });
    try its.one.mailbox.expect(.not_granted, third);
    const thief = try its.one.request(.{ .steal = true });
    try its.one.mailbox.expect(.granted, thief);
    try its.two.mailbox.expect(.stolen, second);
    its.one.registry.release(thief);
    try its.one.expectState(0, 0);
}

test "a request that is aborted is heard of no more, and holds nothing where its grant was on its way" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    for (0..20) |_| {
        const id = try its.one.request(.{});
        // Granted or not by now, nobody knows: it is the test's point.
        if (!its.one.registry.abort(id)) {
            try its.one.mailbox.expect(.granted, id);
            its.one.registry.release(id);
        }
        try its.one.settle();
        try its.two.expectState(0, 0);
    }
    try testing.expectEqual(null, its.one.mailbox.next());
}

test "a page's process that ends has let go of its locks, and of its requests" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var browser: Registry = .init(allocator);
    defer browser.deinit();
    var two: PageProcess = undefined;
    try two.init(&browser);
    defer two.deinit();
    const waits = blk: {
        var one: PageProcess = undefined;
        try one.init(&browser);
        defer one.deinit();
        try one.mailbox.expect(.granted, try one.request(.{}));
        _ = try one.request(.{});
        try one.settle();
        const waits = try two.request(.{});
        try two.expectState(1, 2);
        break :blk waits;
    };
    try two.mailbox.expect(.granted, waits);
    try two.expectState(1, 0);
}

test "a lock whose page is kept in the back/forward cache breaks for another process's request, with ifAvailable too" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    for ([_]web_locks.RequestOptions{ .{}, .{ .if_available = true }, .{ .mode = .shared, .if_available = true } }) |options| {
        its.one.mailbox.is_kept.store(true, .release);
        try its.one.mailbox.expect(.granted, try its.one.request(.{}));
        const id = try its.two.request(options);
        try its.two.mailbox.expect(.granted, id);
        its.two.registry.release(id);
        try its.two.expectState(0, 0);
    }
    // Its environment ends before it has said what becomes of the lock: it is free with that.
    its.one.mailbox.is_kept.store(false, .release);
    try its.one.mailbox.expect(.granted, try its.one.request(.{}));
    its.one.registry.terminate(its.one.client);
    const id = try its.two.request(.{});
    try its.two.mailbox.expect(.granted, id);
}
