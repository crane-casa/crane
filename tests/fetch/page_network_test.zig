//! A page's process has no network: it asks the browser's for every transfer, over the channel between the two (src/fetch/network/messages.zig; GitHub #691). What an agent
//! hears is the same as in one process; what a page's process says is looked at before it counts; and either end may go at any moment.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const ipc = @import("ipc");
const fetch = @import("fetch");
const network = fetch.network;
const NetworkRequest = network.NetworkRequest;
const NetworkScheduler = network.NetworkScheduler;
const NetworkResponse = network.NetworkResponse;
const NetworkError = network.NetworkError;
const messages = network.messages;
const rig_file = @import("page_network_rig");
const Rig = rig_file.Rig;
const Heard = rig_file.Heard;
const HoldServer = @import("netthread1_hold_server.zig").HoldServer;
const TestServer = @import("test_server.zig").TestServer;
const KeepAliveServer = @import("keep_alive_server.zig").KeepAliveServer;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// The page's agent takes what arrives until `reached`.
fn until(scheduler: *NetworkScheduler, what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
    const deadline = give_up.Deadline.default();
    while (!reached(context)) {
        try deadline.check(what);
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
}

/// The same with nobody who takes anything.
fn await_(what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
    const deadline = give_up.Deadline.default();
    while (!reached(context)) {
        try deadline.check(what);
        clock.sleep(std.time.ns_per_ms / 2);
    }
}

fn get(url: []const u8) NetworkRequest {
    return .{ .url = url, .method = "GET", .headers = &.{}, .body = null };
}

fn urlOf(buffer: []u8, server: *TestServer, path: []const u8) ![]const u8 {
    var base: [128]u8 = undefined;
    return std.fmt.bufPrint(buffer, "{s}{s}", .{ server.getBaseUrl(&base), path });
}

fn nothingUnderWay(relay: *network.NetworkRelay) bool {
    return relay.inFlight() == 0;
}

test "a page hears its response's head before the body, and the body as it arrives" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();

    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/parts"));
    var heard: Heard = .{};
    defer heard.deinit();
    _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    server.sendPart();
    try until(&scheduler, "the head", &heard, struct {
        fn f(h: *Heard) bool {
            return h.status != 0;
        }
    }.f);
    try testing.expectEqual(200, heard.status);
    try testing.expectEqual(0, heard.body.items.len);
    server.sendPart();
    try until(&scheduler, "the first part", &heard, struct {
        fn f(h: *Heard) bool {
            return h.body.items.len != 0;
        }
    }.f);
    try testing.expectEqualStrings("first ", heard.body.items);
    try testing.expect(!heard.ended);
    server.sendPart();
    try until(&scheduler, "the end", &heard, Heard.isOver);
    try testing.expect(heard.in_order);
    try testing.expectEqual(null, heard.err);
    try testing.expectEqualStrings("first second", heard.body.items);
    try testing.expectEqual(12, heard.encoded);
    try testing.expectEqual(1, heard.requests_sent);
    try await_("the relay to forget it", rig.relay, nothingUnderWay);
    // What came together is one message: a document's end is not a turn of its loop behind its last bytes.
    try testing.expectEqual(3, rig.browser_end.sent.load(.acquire));
}

test "a connection that a page asks for ahead is the browser's to make, once for its site, and carries its first request" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    if (!@import("kit_curl_share").trust.enabled) return error.SkipZigTest;
    const server = try KeepAliveServer.start(testing.allocator, 1);
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var url_buf: [64]u8 = undefined;
    var ahead = get(try server.url(&url_buf, "/"));
    ahead.early = .connection;
    // (What is no server's address is none here either, and ends nothing.)
    var wrong = ahead;
    wrong.url = "file:///etc/passwd";
    try scheduler.startEarly(&wrong, &rig.route());
    for (0..2) |_| {
        try scheduler.startEarly(&ahead, &rig.route());
        try await_("the connection", server, struct {
            fn f(s: *KeepAliveServer) bool {
                return s.accepted.load(.acquire) == 1;
            }
        }.f);
    }
    try testing.expectEqual(0, server.asked.load(.acquire));
    try testing.expectEqual(0, scheduler.inFlight());
    var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
    var response = try rig.channel.sendAndWait(&get(ahead.url), null, &ended);
    defer response.deinit();
    try testing.expectEqual(200, response.status);
    try testing.expect(response.connection_reused);
    try testing.expectEqual(1, server.accepted.load(.acquire));
    try testing.expectEqual(1, server.asked.load(.acquire));
}

/// The network thread stands still from when it `stands` until it `may_go`: what reaches the browser's process meanwhile reaches it in one turn.
const Standstill = struct {
    stands: std.atomic.Value(bool) = .init(false),
    may_go: std.atomic.Value(bool) = .init(false),
    is_gone: std.atomic.Value(bool) = .init(false),

    fn begin(self: *Standstill, rig: *Rig) !void {
        try rig.browser.networkThread().?.attendTo(.{ .context = self, .turn = turn, .gone = gone });
        try await_("the network thread to stand still", &self.stands, isSet);
    }

    fn end(self: *Standstill) !void {
        self.may_go.store(true, .release);
        try await_("the network thread to go on", &self.is_gone, isSet);
    }

    fn turn(context: *anyopaque, _: u64, _: *network.scheduler.NetworkThread.Waits) ?u64 {
        const self: *Standstill = @ptrCast(@alignCast(context));
        self.stands.store(true, .release);
        await_("the test to let the network thread go on", &self.may_go, isSet) catch {};
        return null;
    }

    fn gone(context: *anyopaque) void {
        const self: *Standstill = @ptrCast(@alignCast(context));
        self.is_gone.store(true, .release);
    }

    fn isSet(flag: *std.atomic.Value(bool)) bool {
        return flag.load(.acquire);
    }
};

test "answers that reach the browser's process together wake the page's once" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();

    // As many as a host has connections for.
    var heard: [6]Heard = @splat(.{});
    defer for (&heard) |*one| one.deinit();
    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/hold"));
    for (&heard) |*one| _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), one.client());
    try server.awaitHolds(heard.len);
    var standstill: Standstill = .{};
    try standstill.begin(&rig);
    server.release();
    try await_("the server's answers", &server, struct {
        fn f(its: *HoldServer) bool {
            return its.answered.load(.acquire) == 6;
        }
    }.f);
    const said = rig.browser_end.sent.load(.acquire);
    const writes = rig.browser_end.writes.load(.acquire);
    try standstill.end();
    try until(&scheduler, "every end", &heard, struct {
        fn f(all: *[6]Heard) bool {
            for (all) |*one| if (!one.ended) return false;
            return true;
        }
    }.f);
    for (&heard) |*one| {
        try testing.expectEqual(null, one.err);
        try testing.expect(one.in_order);
        try testing.expectEqualStrings("ok", one.body.items);
    }
    try testing.expectEqual(6, rig.browser_end.sent.load(.acquire) - said);
    // (Not one: a system may give the thread an answer a moment after the server has written it.)
    try testing.expect(rig.browser_end.writes.load(.acquire) - writes <= 3);
}

test "a whole answer, and one that a thread waits for" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const server = try TestServer.start(testing.allocator);
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();

    const Whole = struct {
        status: u16 = 0,
        body_len: usize = 0,
        err: ?NetworkError = null,
        fn done(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            var response = result catch |err| {
                self.err = err;
                return;
            };
            defer response.deinit();
            self.status = response.status;
            self.body_len = if (response.body) |body| body.len else 0;
        }
        fn isOver(self: *@This()) bool {
            return self.status != 0 or self.err != null;
        }
    };
    var url_buf: [128]u8 = undefined;
    const request = get(try urlOf(&url_buf, server, "/big/3000"));
    var whole: Whole = .{};
    _ = try scheduler.start(testing.allocator, &request, &rig.route(), Whole.done, &whole);
    try until(&scheduler, "the whole answer", &whole, Whole.isOver);
    try testing.expectEqual(null, whole.err);
    try testing.expectEqual(200, whole.status);
    try testing.expectEqual(3000 * 1024, whole.body_len);

    var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
    var response = try rig.channel.sendAndWait(&request, null, &ended);
    defer response.deinit();
    try testing.expectEqual(200, response.status);
    try testing.expectEqual(3000 * 1024, response.body.?.len);
    try testing.expectEqual(3000 * 1024, response.encoded_body_size);
    try testing.expectEqual(1, ended.requests_sent);
}

/// Takes one request after the other, keeps the last one's head and body, and says "ok".
const Taker = struct {
    /// Further lines of its answers' heads.
    says: []const u8 = "",
    head: [4096]u8 = undefined,
    head_len: usize = 0,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    body: std.ArrayList(u8) = .empty,
    requests: std.atomic.Value(u32) = .init(0),

    fn start(self: *Taker) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .says = self.says };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Taker) void {
        self.listener.stop();
        if (self.thread) |thread| thread.join();
        self.listener.close();
        self.body.deinit(testing.allocator);
    }

    fn serve(self: *Taker) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(self: *Taker, stream: std.Io.net.Stream) !void {
        var in_buf: [16 * 1024]u8 = undefined;
        var reader = stream.reader(testing.io, &in_buf);
        const in = &reader.interface;
        const end = while (true) {
            if (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n")) |at| break at + 4;
            try in.fillMore();
        };
        const head = in.buffered()[0..end];
        var length: usize = 0;
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| if (std.ascii.startsWithIgnoreCase(line, "content-length: ")) {
            length = try std.fmt.parseUnsigned(usize, line["content-length: ".len..], 10);
        };
        @memcpy(self.head[0..end], head);
        self.head_len = end;
        in.toss(end);
        const body = try testing.allocator.alloc(u8, length);
        defer testing.allocator.free(body);
        try in.readSliceAll(body);
        self.body.clearRetainingCapacity();
        try self.body.appendSlice(testing.allocator, body);
        _ = self.requests.fetchAdd(1, .release);
        var out_buf: [0]u8 = .{};
        var writer = stream.writer(testing.io, &out_buf);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n{s}\r\nok", .{self.says});
        try writer.interface.flush();
    }

    fn url(self: *Taker, buffer: []u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}/", .{self.listener.port()});
    }
};

test "a long body of a request reaches the server whole, in however many pieces it crossed" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: Taker = .{ .listener = undefined };
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var url_buf: [64]u8 = undefined;
    for ([_]usize{ 0, 1, 256 * 1024, 256 * 1024 + 1, 1_900_000 }) |length| {
        const body = try testing.allocator.alloc(u8, length);
        defer testing.allocator.free(body);
        var prng: std.Random.DefaultPrng = .init(length);
        prng.random().bytes(body);
        var length_buf: [16]u8 = undefined;
        const request: NetworkRequest = .{
            .url = try server.url(&url_buf),
            .method = "POST",
            .headers = &.{.{ .name = "Content-Length", .value = try std.fmt.bufPrint(&length_buf, "{d}", .{length}) }},
            .body = body,
        };
        var heard: Heard = .{};
        defer heard.deinit();
        _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
        try until(&scheduler, "the answer to the upload", &heard, Heard.isOver);
        try testing.expectEqual(null, heard.err);
        try testing.expectEqualStrings("ok", heard.body.items);
        try testing.expectEqualSlices(u8, body, server.body.items);
    }
}

test "cookies are added and kept in the browser's process, and the page's never sees one that script may not" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: Taker = .{ .listener = undefined, .says = "Set-Cookie: secret=2; HttpOnly; Path=/\r\nX-Between: yes\r\nset-cookie: plain=3; Path=/\r\n" };
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var url_buf: [64]u8 = undefined;
    const url = try server.url(&url_buf);
    // The whole algorithm, on a thread that waits.
    for ([_][]const u8{ "", "secret=2; plain=3" }) |expected| {
        const request = try fetch.internal.InternalRequest.init(testing.allocator, url);
        defer request.deinit();
        request.network = &rig.page;
        request.cookie_jar = &rig.no_jar;
        request.credentials_mode = .include;
        request.cache_mode = .no_store;
        var result = try fetch.algorithms.fetch(testing.allocator, request, .{});
        defer result.timing_info.deinit();
        const response = result.response;
        defer response.deinit();
        try testing.expectEqual(200, response.status);
        const head = server.head[0..server.head_len];
        const at = std.mem.indexOf(u8, head, "\r\nCookie: ");
        if (expected.len == 0) try testing.expectEqual(null, at) else {
            const from = head[at.? + "\r\nCookie: ".len ..];
            try testing.expectEqualStrings(expected, from[0..std.mem.indexOf(u8, from, "\r\n").?]);
        }
        try testing.expect(!response.header_list.contains("Set-Cookie"));
        try testing.expect(response.header_list.contains("X-Between"));
    }
    try testing.expectEqual(2, rig.jar.count());
    try testing.expectEqual(0, rig.no_jar.count());
    // A request without credentials has none, and keeps none.
    rig.jar.clear();
    const request = try fetch.internal.InternalRequest.init(testing.allocator, url);
    defer request.deinit();
    request.network = &rig.page;
    request.cookie_jar = &rig.no_jar;
    request.credentials_mode = .omit;
    var result = try fetch.algorithms.fetch(testing.allocator, request, .{});
    defer result.timing_info.deinit();
    defer result.response.deinit();
    try testing.expectEqual(null, std.mem.indexOf(u8, server.head[0..server.head_len], "Cookie"));
    try testing.expectEqual(0, rig.jar.count());
    try testing.expect(!result.response.header_list.contains("Set-Cookie"));
}

/// DevTools' part in the browser's process.
const Watching = struct {
    sent: u32 = 0,
    answered: u32 = 0,
    is_right: bool = true,

    fn watcher(self: *Watching) network.NetworkRelay.Watcher {
        return .{ .context = self, .sent = hearSent, .answered = hearAnswered };
    }

    fn of(context: *anyopaque, watched: NetworkRequest.Watched) *Watching {
        const self: *Watching = @ptrCast(@alignCast(context));
        if (!std.meta.eql(watched, .{ .request = 7, .tab = 8, .worker = 9 })) self.is_right = false;
        return self;
    }

    fn hearSent(context: *anyopaque, watched: NetworkRequest.Watched, url: []const u8, headers: []const NetworkRequest.Header) void {
        const self = of(context, watched);
        self.sent += 1;
        self.is_right = self.is_right and std.mem.startsWith(u8, url, "http://127.0.0.1:") and headers.len == 1 and std.mem.eql(u8, headers[0].name, "Cookie") and std.mem.eql(u8, headers[0].value, "secret=1");
    }

    fn hearAnswered(context: *anyopaque, watched: NetworkRequest.Watched, response: *const NetworkResponse) void {
        const self = of(context, watched);
        self.answered += 1;
        for (response.headers) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "Set-Cookie")) break;
        } else self.is_right = false;
    }
};

test "whoever watches a page's request hears the headers that the page's process does not have" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: Taker = .{ .listener = undefined, .says = "Set-Cookie: secret=1; HttpOnly; Path=/\r\n" };
    try server.start();
    defer server.stop();
    var watching: Watching = .{};
    var rig: Rig = undefined;
    try rig.initWatched(.{}, watching.watcher());
    defer rig.deinit();
    var url_buf: [64]u8 = undefined;
    const url = try server.url(&url_buf);
    var request = get(url);
    request.headers = &.{.{ .name = "Cookie", .value = "" }};
    request.cookies = .{ .is_top_level_navigation = true, .client_has_cross_site_ancestor = false, .has_storage_access = false, .initiator = url, .url_list = &.{url}, .dropped_cross_site = false, .method = "GET", .top_level_site = null };
    // The first one sets the cookie, unwatched; of the second it is heard.
    for (0..2) |_| {
        var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
        var response = try rig.channel.sendAndWait(&request, null, &ended);
        response.deinit();
        request.watched = .{ .request = 7, .tab = 8, .worker = 9 };
    }
    try testing.expectEqual(1, watching.sent);
    try testing.expectEqual(1, watching.answered);
    try testing.expect(watching.is_right);
}

test "a body that the page does not read stops at the bound, in both processes together, and goes on when it is read" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const server = try TestServer.start(testing.allocator);
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    const kib = 40 * 1024;
    var url_buf: [128]u8 = undefined;
    const request = get(try urlOf(&url_buf, server, std.fmt.comptimePrint("/big/{d}", .{kib})));
    var heard: Heard = .{};
    defer heard.deinit();
    const job = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    // Nobody pumps: what the page's process holds comes to the bound, and stays there.
    const Held = struct {
        ex: *network.scheduler.Exchange,
        fn bytes(self: @This()) usize {
            std.Io.Threaded.mutexLockUncancelable(&self.ex.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.ex.mutex);
            return self.ex.body_len;
        }
        fn isFull(self: @This()) bool {
            return self.bytes() >= network.scheduler.max_buffered;
        }
    };
    const held: Held = .{ .ex = job.exchange };
    try await_("the bound", held, Held.isFull);
    clock.sleep(20 * std.time.ns_per_ms);
    // (One write of curl's past it at most.)
    try testing.expect(held.bytes() < network.scheduler.max_buffered + 1024 * 1024);
    // A reader that stops for a while hears nothing in that time.
    _ = scheduler.pump();
    scheduler.pause(job);
    const before = heard.body.items.len;
    for (0..20) |_| {
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms);
    }
    try testing.expectEqual(before, heard.body.items.len);
    try testing.expect(!heard.ended);
    scheduler.unpause(job);
    try until(&scheduler, "the whole body", &heard, Heard.isOver);
    try testing.expectEqual(null, heard.err);
    try testing.expectEqual(kib * 1024, heard.body.items.len);
    try testing.expect(heard.in_order);
}

test "a transfer that the page cancels is over in the browser's process, whenever it is cancelled" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/hold"));
    var heard: Heard = .{};
    defer heard.deinit();
    // At once, before the browser's process may have it; and once the server has it.
    scheduler.cancel(try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client()));
    const job = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    try await_("the request", &server, struct {
        fn f(s: *HoldServer) bool {
            return s.holds.load(.acquire) != 0;
        }
    }.f);
    scheduler.cancel(job);
    try testing.expectEqual(0, scheduler.inFlight());
    try await_("the relay to drop it", rig.relay, nothingUnderWay);
    _ = scheduler.pump();
    try testing.expect(!heard.ended);
    try testing.expectEqual(0, heard.status);
    // The channel is as it was.
    var next: Heard = .{};
    defer next.deinit();
    var mark_buf: [128]u8 = undefined;
    const mark = get(try server.url(&mark_buf, "/mark"));
    _ = try scheduler.startStreaming(testing.allocator, &mark, &rig.route(), next.client());
    try until(&scheduler, "the next transfer", &next, Heard.isOver);
    try testing.expectEqualStrings("ok", next.body.items);
}

test "a page's process that goes in the middle of its transfers leaves nothing behind but what it kept alive" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    var url_buf: [128]u8 = undefined;
    const held = get(try server.url(&url_buf, "/hold"));
    var heard: [2]Heard = @splat(.{});
    defer for (&heard) |*one| one.deinit();
    _ = try scheduler.startStreaming(testing.allocator, &held, &rig.route(), heard[0].client());
    try await_("the request", &server, struct {
        fn f(s: *HoldServer) bool {
            return s.holds.load(.acquire) != 0;
        }
    }.f);
    // The last thing that it says, and it goes.
    var mark_buf: [128]u8 = undefined;
    var beacon = get(try server.url(&mark_buf, "/mark"));
    beacon.keepalive = true;
    const job = try scheduler.startStreaming(testing.allocator, &beacon, &rig.route(), heard[1].client());
    try testing.expect(scheduler.requestHasLeft(job));
    rig.endPage();
    try testing.expectEqual(0, rig.relay.inFlight());
    try await_("the beacon", &server, struct {
        fn f(s: *HoldServer) bool {
            return s.marks.load(.acquire) != 0;
        }
    }.f);
    // What still runs in the page's process, if it did, hears that its transfers failed.
    try until(&scheduler, "the end of both", &heard, struct {
        fn f(both: *[2]Heard) bool {
            return both[0].ended and both[1].ended;
        }
    }.f);
    try testing.expectEqual(NetworkError.ConnectionReset, heard[0].err.?);
    scheduler.deinit();
}

test "with no browser there every transfer fails, those that begin after it too" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    rig.browser_end.close();
    for (&rig.threads) |*thread| {
        thread.*.?.join();
        thread.* = null;
    }
    const request = get("http://127.0.0.1:1/");
    var heard: Heard = .{};
    defer heard.deinit();
    _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    try until(&scheduler, "the failure", &heard, Heard.isOver);
    try testing.expectEqual(NetworkError.ConnectionReset, heard.err.?);
    var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
    try testing.expectError(NetworkError.ConnectionReset, rig.channel.sendAndWait(&request, null, &ended));
}

test "a thread that waits for an answer goes on once its wait is over" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var url_buf: [128]u8 = undefined;
    const request = get(try server.url(&url_buf, "/hold"));
    const Waiting = struct {
        channel: *network.NetworkChannel,
        request: *const NetworkRequest,
        blocking: fetch.internal.BlockingWait = .{},
        result: ?NetworkError = null,
        fn run(self: *@This()) void {
            var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
            var response = self.channel.sendAndWait(self.request, &self.blocking, &ended) catch |err| {
                self.result = err;
                return;
            };
            response.deinit();
        }
    };
    var waiting: Waiting = .{ .channel = rig.channel, .request = &request };
    const thread: std.Thread = try .spawn(.{}, Waiting.run, .{&waiting});
    try server.awaitHolds(1);
    waiting.blocking.end();
    thread.join();
    try testing.expectEqual(NetworkError.Aborted, waiting.result.?);
    try await_("the relay to drop it", rig.relay, nothingUnderWay);
}

/// What a page's process says that is none of Crane's, with the browser's end listening and nobody at this one.
fn expectCutOff(said: []const messages.FromPage) !void {
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    for (said) |one| _ = rig.page_end.tell(.network, messages.FromPage, one);
    try await_("the channel's end", rig.browser_end, ipcIsOver);
    try testing.expectEqual(ipc.End.malformed, rig.browser_end.ended.load(.acquire));
}

fn ipcIsOver(channel: *ipc.Channel) bool {
    return channel.isOver();
}

test "a page's process that says what no such process says is cut off" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const request: messages.Request = .of(&get("http://127.0.0.1:1/"));
    var post = request;
    post.body = "ab";
    const start: messages.FromPage = .{ .start = .{ .id = 5, .request = request, .body_len = 0 } };
    try expectCutOff(&.{ start, start });
    try expectCutOff(&.{.{ .start = .{ .id = 0, .request = request, .body_len = 0 } }});
    try expectCutOff(&.{.{ .start = .{ .id = 1, .request = request, .body_len = 1 } }});
    try expectCutOff(&.{.{ .start = .{ .id = 1, .request = post, .body_len = 1 } }});
    try expectCutOff(&.{ .{ .start = .{ .id = 1, .request = post, .body_len = 3 } }, .{ .more_body = .{ .id = 1, .bytes = "cd" } } });
    try expectCutOff(&.{.{ .more_body = .{ .id = 9, .bytes = "" } }});
    try expectCutOff(&.{.{ .cancel = 9 }});
    try expectCutOff(&.{.{ .taken = .{ .id = 9, .bytes = 0 } }});
    try expectCutOff(&.{.{ .decided = .{ .id = 9, .keep = true } }});
    const later: messages.FromPage = .{ .later = .{ .id = 5, .request = request, .preflight = null, .behind = 0 } };
    try expectCutOff(&.{ later, later });
    try expectCutOff(&.{.{ .later = .{ .id = 1, .request = request, .preflight = request, .behind = 0 } }});
    try expectCutOff(&.{.{ .later = .{ .id = 1, .request = request, .preflight = null, .behind = 1 } }});
    var instead = request;
    instead.instead_of = 1;
    try expectCutOff(&.{.{ .start = .{ .id = 1, .request = instead, .body_len = 0 } }});
}

test "more taken than was sent is no word of a page's process" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var url_buf: [128]u8 = undefined;
    const request: messages.Request = .of(&get(try server.url(&url_buf, "/hold")));
    try testing.expect(rig.page_end.tell(.network, messages.FromPage, .{ .start = .{ .id = 1, .request = request, .body_len = 0 } }));
    try server.awaitHolds(1);
    try testing.expect(rig.page_end.tell(.network, messages.FromPage, .{ .taken = .{ .id = 1, .bytes = 1 } }));
    try await_("the channel's end", rig.browser_end, ipcIsOver);
    try testing.expectEqual(ipc.End.malformed, rig.browser_end.ended.load(.acquire));
}

test "a request that may not go out fails for its page, and reaches nobody" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var url_buf: [128]u8 = undefined;
    var request = get(try server.url(&url_buf, "/mark"));
    request.headers = &.{.{ .name = "Host", .value = "other.test" }};
    var heard: Heard = .{};
    defer heard.deinit();
    _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    try until(&scheduler, "the refusal", &heard, Heard.isOver);
    try testing.expectEqual(NetworkError.InvalidUrl, heard.err.?);
    try testing.expectEqual(0, server.marks.load(.acquire));
}

test "the browser's process takes the next proxy of its list, and the page's hears one answer" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: HoldServer = undefined;
    try server.start();
    defer server.stop();
    // A port that nobody listens at any more.
    var gone = try LoopbackListener.open(.{});
    const nobody = gone.port();
    gone.stop();
    gone.close();
    var rules_buf: [96]u8 = undefined;
    var rules = try network.NetworkContext.ProxyRules.parse(testing.allocator, try std.fmt.bufPrint(&rules_buf, "http=127.0.0.1:{d},127.0.0.1:{d}", .{ nobody, server.listener.port() }), "");
    defer rules.deinit();
    var rig: Rig = undefined;
    try rig.init(.{ .proxy = .{ .rules = &rules } });
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var request = get("http://shop.test/");
    request.method = "POST";
    request.body = "pay 1";
    var heard: Heard = .{};
    defer heard.deinit();
    _ = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
    try until(&scheduler, "the answer by the second proxy", &heard, Heard.isOver);
    try testing.expectEqual(null, heard.err);
    try testing.expectEqualStrings("ok", heard.body.items);
    try testing.expect(heard.in_order);
}

test "many transfers at once, some of them cancelled at random, and each that ends has its own bytes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const server = try TestServer.start(testing.allocator);
    defer server.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var scheduler: NetworkScheduler = .init(testing.allocator);
    defer scheduler.deinit();
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    const One = struct { heard: Heard = .{}, job: ?*NetworkScheduler.Job = null, kib: usize = 0, cancelled: bool = false };
    var all: [40]One = @splat(.{});
    defer for (&all) |*one| one.heard.deinit();
    for (&all) |*one| {
        one.kib = random.uintLessThan(usize, 300);
        var path_buf: [32]u8 = undefined;
        var url_buf: [160]u8 = undefined;
        const request = get(try urlOf(&url_buf, server, try std.fmt.bufPrint(&path_buf, "/big/{d}", .{one.kib})));
        one.job = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), one.heard.client());
    }
    const deadline = give_up.Deadline.default();
    while (scheduler.inFlight() != 0) {
        try deadline.check("the transfers");
        _ = scheduler.pump();
        const one = &all[random.uintLessThan(usize, all.len)];
        if (!one.heard.ended and !one.cancelled) switch (random.uintLessThan(u32, 24)) {
            0 => {
                one.cancelled = true;
                scheduler.cancel(one.job.?);
            },
            1...4 => scheduler.pause(one.job.?),
            else => {},
        };
        for (&all) |*other| if (!other.heard.ended and !other.cancelled) if (random.uintLessThan(u32, 3) == 0) scheduler.unpause(other.job.?);
        clock.sleep(std.time.ns_per_ms / 4);
    }
    for (&all) |*one| {
        try testing.expect(one.heard.in_order);
        if (one.cancelled) continue;
        try testing.expectEqual(null, one.heard.err);
        try testing.expectEqual(one.kib * 1024, one.heard.body.items.len);
    }
    try await_("the relay to forget them", rig.relay, nothingUnderWay);
}

test "the threads of a page's process, its window's and its workers', ask at once, and each is answered" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const Asker = struct {
        rig: *Rig,
        /// Those that were answered as they are to be: nothing has a network here.
        answered: u32 = 0,

        fn run(self: *@This()) void {
            var request = get("http://127.0.0.1:1/");
            request.offline = true;
            for (0..1500) |_| {
                var ended: network.scheduler.StreamClient.Ended = .{ .at_ns = 0, .requests_sent = 0 };
                if (self.rig.channel.sendAndWait(&request, null, &ended)) |response| {
                    var its = response;
                    its.deinit();
                } else |err| if (err == error.NetworkUnreachable) {
                    self.answered += 1;
                }
            }
        }
    };
    var askers: [4]Asker = @splat(.{ .rig = &rig });
    var threads: [askers.len]std.Thread = undefined;
    for (&threads, &askers) |*thread, *asker| thread.* = try .spawn(.{}, Asker.run, .{asker});
    for (threads) |thread| thread.join();
    try testing.expectEqual(ipc.End.open, rig.browser_end.ended.load(.acquire));
    for (askers) |asker| try testing.expectEqual(1500, asker.answered);
}
