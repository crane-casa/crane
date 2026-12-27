//! A page's process and the browser's, as far as their network goes, in one program: two network contexts and the two ends of a channel, each read on a thread of its own, so
//! that every message crosses as bytes, and the leak checker sees both (GitHub #691).

const std = @import("std");
const testing = std.testing;
const ipc = @import("ipc");
const platform = @import("platform");
const fetch = @import("fetch");
const network = fetch.network;
const CookieJar = fetch.internal.CookieJar;

pub const Rig = struct {
    /// The browser's: its network context, the one with a network.
    browser: network.NetworkContext,
    jar: CookieJar,
    browser_end: *ipc.Channel,
    relay: *network.NetworkRelay,
    /// The page's process: its own, which asks.
    page: network.NetworkContext,
    /// Its jar, which says that a request has cookies and has none itself.
    no_jar: CookieJar,
    page_end: *ipc.Channel,
    channel: *network.NetworkChannel,
    threads: [2]?std.Thread = @splat(null),

    pub fn init(self: *Rig, options: network.NetworkContext.Options) !void {
        try self.initWatched(options, null);
    }

    pub fn initWatched(self: *Rig, options: network.NetworkContext.Options, watcher: ?network.NetworkRelay.Watcher) !void {
        try network.globalInit();
        errdefer network.globalCleanup();
        const ends = try platform.newPageChannelPair();
        self.threads = @splat(null);
        self.browser = .init(testing.allocator);
        errdefer self.browser.deinit();
        try self.browser.configure(options);
        self.browser_end = try .create(testing.allocator, ends[0], .browser);
        errdefer self.browser_end.release();
        self.jar = .init(testing.allocator);
        errdefer self.jar.deinit();
        self.no_jar = .init(testing.allocator);
        errdefer self.no_jar.deinit();
        self.relay = try .create(&self.browser, &self.jar, self.browser_end);
        errdefer self.relay.release();
        self.relay.watcher = watcher;
        self.page = .init(testing.allocator);
        errdefer self.page.deinit();
        self.page_end = try .create(testing.allocator, ends[1], .page);
        errdefer self.page_end.release();
        self.channel = try .create(testing.allocator, self.page_end);
        errdefer self.channel.destroy();
        self.page.channel = self.channel;
        self.threads[0] = try .spawn(.{}, ipc.Channel.run, .{self.browser_end});
        errdefer {
            self.browser_end.close();
            self.threads[0].?.join();
        }
        self.threads[1] = try .spawn(.{}, ipc.Channel.run, .{self.page_end});
    }

    /// By which way the page's requests go.
    pub fn route(self: *Rig) network.Route {
        return self.page.routeFor("");
    }

    /// The page's process goes, as the browser sees it. Its schedulers have ended, or hear it.
    pub fn endPage(self: *Rig) void {
        self.page_end.close();
        for (&self.threads) |*thread| {
            if (thread.*) |one| one.join();
            thread.* = null;
        }
    }

    pub fn deinit(self: *Rig) void {
        self.endPage();
        self.channel.destroy();
        self.page_end.release();
        self.page.deinit();
        self.relay.release();
        self.browser_end.release();
        self.browser.deinit();
        self.jar.deinit();
        self.no_jar.deinit();
        network.globalCleanup();
    }
};

/// Whoever hears a stream, and what it heard.
pub const Heard = struct {
    status: u16 = 0,
    body: std.ArrayList(u8) = .empty,
    encoded: u64 = 0,
    ended: bool = false,
    err: ?network.NetworkError = null,
    requests_sent: u32 = 0,
    in_order: bool = true,

    pub fn client(self: *Heard) network.scheduler.StreamClient {
        return .{ .context = self, .head = head, .data = data, .end = end, .encoded = encodedSoFar, .ended = endedWith };
    }

    pub fn deinit(self: *Heard) void {
        self.body.deinit(testing.allocator);
    }

    fn of(context: ?*anyopaque) *Heard {
        return @ptrCast(@alignCast(context.?));
    }

    fn head(context: ?*anyopaque, response: network.NetworkResponse) void {
        const self = of(context);
        var its = response;
        defer its.deinit();
        if (self.status != 0 or self.ended or self.body.items.len != 0) self.in_order = false;
        self.status = its.status;
    }

    fn data(context: ?*anyopaque, bytes: []const u8) void {
        const self = of(context);
        if (self.status == 0 or self.ended) self.in_order = false;
        self.body.appendSlice(testing.allocator, bytes) catch @panic("no memory");
    }

    fn encodedSoFar(context: ?*anyopaque, total: u64) void {
        const self = of(context);
        if (total < self.encoded) self.in_order = false;
        self.encoded = total;
    }

    fn endedWith(context: ?*anyopaque, last: network.scheduler.StreamClient.Ended) void {
        of(context).requests_sent = last.requests_sent;
    }

    fn end(context: ?*anyopaque, result: network.NetworkError!void) void {
        const self = of(context);
        if (self.ended) self.in_order = false;
        self.ended = true;
        result catch |err| {
            self.err = err;
        };
    }

    pub fn isOver(self: *Heard) bool {
        return self.ended;
    }
};
