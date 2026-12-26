//! What a Browser keeps of its connections (GitHub #1681).
//!
//! curl keeps four connections for each transfer that runs as another one
//! ends, unless it is told a number: so at the end of a page's burst it closed
//! all but four, one with each transfer that ended, and the next burst made
//! them anew, three round trips each. Chrome, Firefox and Safari find them
//! again.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const network = fetch.network;
const setup_file = @import("refused_upload_setup.zig");
const Outcome = setup_file.Outcome;
const Page = setup_file.Page;
const h2_server = setup_file.server_file;
const give_up = @import("give_up");
const clock = @import("clock");
const KeepAliveServer = @import("keep_alive_server.zig").KeepAliveServer;

/// A Browser's network, and a page of it.
const Browser = struct {
    context: network.NetworkContext,
    page: Page,

    fn init(self: *Browser) !void {
        try network.globalInit();
        self.context = network.NetworkContext.init(testing.allocator);
        self.page = Page.init(testing.allocator);
    }

    fn deinit(self: *Browser) void {
        self.page.deinit();
        self.context.deinit();
        network.globalCleanup();
    }

    fn ask(self: *Browser, url: []const u8, version: network.HttpVersion, outcome: *Outcome) !void {
        const request: network.NetworkRequest = .{
            .url = url,
            .method = "GET",
            .headers = &.{},
            .body = null,
            .http_version = version,
            .network = &self.context,
            .cert_options = self.context.certOptions(),
            .priority = .{},
        };
        _ = try self.page.start(testing.allocator, &request, Outcome.record, outcome);
    }

    /// The page takes what arrives until `reached`.
    fn until(self: *Browser, what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
        const deadline = give_up.Deadline.default();
        while (!reached(context)) {
            try deadline.check(what);
            _ = self.page.pump();
            clock.sleep(std.time.ns_per_ms);
        }
    }

    /// One request to each server, all of them at once, and their answers.
    fn askEach(self: *Browser, servers: []const *KeepAliveServer) !void {
        var outcomes: [max_servers]Outcome = @splat(.{});
        for (servers, outcomes[0..servers.len]) |server, *outcome| {
            var buffer: [64]u8 = undefined;
            try self.ask(try server.url(&buffer, "/"), .http_1_1, outcome);
        }
        try self.until("the answers", @as([]const Outcome, outcomes[0..servers.len]), Outcome.allArrived);
        for (outcomes[0..servers.len]) |*outcome| try outcome.expectOk();
    }

    const max_servers = 16;
};

const Servers = struct {
    list: [Browser.max_servers]*KeepAliveServer = undefined,
    count: usize = 0,

    fn start(self: *Servers, count: usize) !void {
        while (self.count < count) : (self.count += 1) self.list[self.count] = try KeepAliveServer.start(testing.allocator, 1);
    }

    fn stop(self: *Servers) void {
        for (self.all()) |server| server.stop();
    }

    fn all(self: *Servers) []*KeepAliveServer {
        return self.list[0..self.count];
    }
};

test "six requests at once, and again, and again, take six connections over HTTP/1.1" {
    const server = try KeepAliveServer.start(testing.allocator, 6);
    defer server.stop();
    var browser: Browser = undefined;
    try browser.init();
    defer browser.deinit();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "/");
    for (0..3) |_| {
        var outcomes: [6]Outcome = @splat(.{});
        for (&outcomes) |*outcome| try browser.ask(url, .http_1_1, outcome);
        try browser.until("the answers", @as([]const Outcome, &outcomes), Outcome.allArrived);
        for (&outcomes) |*outcome| try outcome.expectOk();
        try testing.expectEqual(@as(u32, 6), server.accepted.load(.acquire));
    }
}

test "a page that has used twelve servers finds its connection to each of them again" {
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(12);
    var browser: Browser = undefined;
    try browser.init();
    defer browser.deinit();
    try browser.askEach(servers.all());
    // One after the other, so that each ends while nothing else runs.
    for (servers.all()) |*server| try browser.askEach(server[0..1]);
    try browser.askEach(servers.all());
    for (servers.all()) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "a page that has used eight servers over HTTP/2 finds its connection to each of them again" {
    if (!setup_file.runs) return error.SkipZigTest;
    var servers: [8]*h2_server.Server = undefined;
    var count: usize = 0;
    defer for (servers[0..count]) |server| server.deinit();
    while (count < servers.len) : (count += 1) servers[count] = try h2_server.Server.start(testing.allocator, .{ .times = 0 });
    var browser: Browser = undefined;
    try browser.init();
    defer browser.deinit();
    try browser.context.configure(.{ .ca_bundle_path = h2_server.root_pem });
    for (0..3) |_| for (servers) |server| {
        var buffer: [160]u8 = undefined;
        var outcome: Outcome = .{};
        try browser.ask(try server.url(&buffer, "/one"), .http_2, &outcome);
        try browser.until("the answer", &outcome, Outcome.arrived);
        try outcome.expectOk();
        try testing.expectEqual(@as(?network.HttpVersion, .http_2), outcome.version);
    };
    for (servers) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}

test "a request that is answered while its thread waits leaves the other connections alone" {
    // Such a request (a synchronous one, some scripts) runs on a multi handle
    // of its own, whose number curl sets to five.
    var servers: Servers = .{};
    defer servers.stop();
    try servers.start(9);
    var browser: Browser = undefined;
    try browser.init();
    defer browser.deinit();
    try browser.askEach(servers.all());
    for (0..4) |_| {
        var buffer: [64]u8 = undefined;
        const request = try fetch.internal.InternalRequest.init(testing.allocator, try servers.all()[0].url(&buffer, "/"));
        defer request.deinit();
        request.network = &browser.context;
        request.cache_mode = .no_store;
        // The pool of the others.
        request.credentials_mode = .omit;
        var result = try fetch.algorithms.fetch(testing.allocator, request, .{});
        defer result.deinit();
        try testing.expectEqual(@as(u16, 200), result.response.status);
    }
    try testing.expectEqual(@as(usize, 1), browser.context.connectionPoolCount());
    try browser.askEach(servers.all());
    for (servers.all()) |server| try testing.expectEqual(@as(u32, 1), server.accepted.load(.acquire));
}
