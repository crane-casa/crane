//! What a page's process is to send later, the browser's sends once that one has gone (src/fetch/algorithms/put_off.zig; GitHub #691, #2237, #2241). The two ends of
//! the channel between them, in one program; the whole of it with a page is tests/devtools/procs691_put_off_test.zig.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const ipc = @import("ipc");
const fetch = @import("fetch");
const network = fetch.network;
const messages = network.messages;
const relay = network.relay;
const InternalRequest = fetch.internal.InternalRequest;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const Rig = @import("page_network_rig").Rig;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// Answers each connection on a thread of its own, closes it, and keeps a line of every request: its method, its path, its body.
const Server = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    answering: std.atomic.Value(u32) = .init(0),
    mutex: std.Io.Mutex = .init,
    lines: std.ArrayList(u8) = .empty,
    /// Preflights are answered from now on.
    answers: std.atomic.Value(bool) = .init(false),

    fn start(self: *Server) !void {
        self.* = .{ .listener = try .open(.{}) };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Server) void {
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        const waiting: give_up.Deadline = .default();
        while (self.answering.load(.acquire) != 0 and waiting.on("the last answers")) clock.sleep(std.time.ns_per_ms / 2);
        self.lines.deinit(testing.allocator);
    }

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            _ = self.answering.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch @panic("no thread to answer on");
            thread.detach();
        }
    }

    fn answerAndClose(self: *Server, stream: std.Io.net.Stream) void {
        defer _ = self.answering.fetchSub(1, .acq_rel);
        defer stream.close(testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Server, stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        const in = &reader.interface;
        while (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n") == null) try in.fillMore();
        const head_len = std.mem.indexOf(u8, in.buffered(), "\r\n\r\n").? + 4;
        const head = try testing.allocator.dupe(u8, in.buffered()[0..head_len]);
        defer testing.allocator.free(head);
        in.toss(head_len);
        const name = "\r\nContent-Length: ";
        const body_len = if (std.mem.indexOf(u8, head, name)) |at| try std.fmt.parseInt(usize, head[at + name.len ..][0..std.mem.indexOfScalar(u8, head[at + name.len ..], '\r').?], 10) else 0;
        const body = try in.readAllocAll(testing.allocator, body_len);
        defer testing.allocator.free(body);
        {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            try self.lines.print(testing.allocator, "{s} {s}\n", .{ head[0..std.mem.indexOf(u8, head, " HTTP/").?], body });
        }
        const waiting: give_up.Deadline = .default();
        while (std.mem.startsWith(u8, head, "OPTIONS") and !self.answers.load(.acquire)) {
            try waiting.check("the answer to a preflight");
            clock.sleep(std.time.ns_per_ms / 2);
        }
        var output: [256]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        try writer.interface.writeAll("HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: http://page.test\r\nAccess-Control-Allow-Headers: content-type\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return writer.interface.flush();
    }

    /// `browser` ends, and waits for what is to be sent (`NetworkContext.sendKept`): only then are preflights answered.
    fn endWith(self: *Server, browser: *network.NetworkContext) !void {
        const answering = try std.Thread.spawn(.{}, answerOnce, .{ self, browser.networkThread().? });
        browser.sendKept(give_up.default_ms);
        answering.join();
    }

    fn answerOnce(self: *Server, thread: *network.scheduler.NetworkThread) void {
        const waiting: give_up.Deadline = .default();
        while (thread.kept_have_left.load(.acquire) == null and waiting.on("the end of the browser's network")) clock.sleep(std.time.ns_per_ms / 2);
        self.answers.store(true, .release);
    }

    /// How many requests have come that are `line`.
    fn count(self: *Server, line: []const u8) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var found: usize = 0;
        var lines = std.mem.tokenizeScalar(u8, self.lines.items, '\n');
        while (lines.next()) |one| {
            if (std.mem.eql(u8, one, line)) found += 1;
        }
        return found;
    }

    fn awaitLine(self: *Server, line: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (self.count(line) == 0) {
            try waiting.check(line);
            clock.sleep(std.time.ns_per_ms / 2);
        }
    }
};

/// A request of a page at http://page.test to `path` of `server`, as a deferred fetch has it once it is populated.
fn requestTo(rig: *Rig, server: *Server, path: []const u8) !*InternalRequest {
    var url: [128]u8 = undefined;
    const request = try InternalRequest.init(testing.allocator, try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}{s}", .{ server.listener.port(), path }));
    errdefer request.deinit();
    try request.setOrigin("http://page.test");
    request.network = &rig.page;
    request.network_partition_key = try testing.allocator.dupe(u8, "http://page.test");
    request.cookie_jar = &rig.no_jar;
    request.mode = .cors;
    request.unsafe_request = true;
    request.service_workers_mode = .none;
    request.keepalive = true;
    return request;
}

/// `requestTo` that needs a preflight.
fn jsonTo(rig: *Rig, server: *Server, path: []const u8) !*InternalRequest {
    const request = try requestTo(rig, server, path);
    errdefer request.deinit();
    try request.setMethod("POST");
    try request.header_list.append("Content-Type", "application/json");
    request.body = .{ .body = try fetch.internal.Body.fromBytes(testing.allocator, "{}") };
    return request;
}

/// What the browser's process keeps for the page once it has heard all that the page's has said: how many, and how much they count. The browser's reading thread keeps
/// them, and what orders it and this one is a socket, which the thread checker does not see through: so both look under one lock before that, and behind it.
fn keptOf(rig: *Rig) [2]usize {
    const icon = .{ "http://page.test", "http://page.test/icon" };
    _ = rig.page.isIconMissing(icon[0], icon[1]);
    _ = rig.browser.isIconMissing(icon[0], icon[1]);
    defer {
        _ = rig.browser.isIconMissing(icon[0], icon[1]);
        _ = rig.page.isIconMissing(icon[0], icon[1]);
    }
    return .{ rig.relay.later.count(), rig.relay.later_counted };
}

test "what a page has put off goes out once its process has gone, behind its preflight and before the browser ends; and not what the page sent itself, or gave up" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: Server = undefined;
    try server.start();
    defer server.stop();
    {
        var rig: Rig = undefined;
        try rig.init(.{});
        defer rig.deinit();
        var kept: [2]*InternalRequest = undefined;
        kept[0] = try requestTo(&rig, &server, "/get");
        kept[1] = try jsonTo(&rig, &server, "/post");
        for (kept) |request| fetch.algorithms.put_off.keepWithBrowser(request);

        const sent = try requestTo(&rig, &server, "/sent");
        fetch.algorithms.put_off.keepWithBrowser(sent);
        var result = try fetch.algorithms.fetch(testing.allocator, sent, .{});
        try testing.expectEqual(200, result.response.status);
        result.response.deinit();
        result.timing_info.deinit();
        const given_up = try requestTo(&rig, &server, "/given-up");
        fetch.algorithms.put_off.keepWithBrowser(given_up);
        try testing.expectEqual(3, keptOf(&rig)[0]);
        given_up.deinit();
        sent.deinit();
        try testing.expectEqual(2, keptOf(&rig)[0]);

        // Its process goes, and the two with it.
        rig.endPage();
        for (kept) |request| request.deinit();
        // The browser ends as well, once they have left it.
        try server.endWith(&rig.browser);
    }
    try server.awaitLine("OPTIONS /post ");
    try server.awaitLine("POST /post {}");
    try server.awaitLine("GET /get ");
    for ([_]struct { []const u8, usize }{ .{ "GET /get ", 1 }, .{ "OPTIONS /post ", 1 }, .{ "POST /post {}", 1 }, .{ "GET /sent ", 1 }, .{ "GET /given-up ", 0 } }) |line| {
        try testing.expectEqual(line[1], server.count(line[0]));
    }
}

/// A page that waits for no answer.
const Nobody = struct {
    fn client(self: *Nobody) AsyncFetch.Client {
        return .{ .context = self, .done = done, .alive = alive, .gone = gone };
    }

    fn done(_: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        var result = outcome catch return;
        result.deinit();
    }

    fn alive(_: *anyopaque) bool {
        return true;
    }

    fn gone(_: *anyopaque) void {}
};

test "a request that outlives its page follows the preflight that has gone out, whose answer comes when the page's process has gone and before the browser ends" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var server: Server = undefined;
    try server.start();
    defer server.stop();
    {
        var rig: Rig = undefined;
        try rig.init(.{});
        defer rig.deinit();
        var fetches: fetch.algorithms.AgentFetches = .init(testing.allocator);
        var nobody: Nobody = .{};
        const last = try AsyncFetch.start(testing.allocator, try jsonTo(&rig, &server, "/last"), .{}, &fetches, nobody.client());
        // One that ends with its page has nothing kept of it.
        const other = try jsonTo(&rig, &server, "/other");
        other.keepalive = false;
        const ends = try AsyncFetch.start(testing.allocator, other, .{}, &fetches, nobody.client());
        try testing.expectEqual(1, keptOf(&rig)[0]);
        try server.awaitLine("OPTIONS /last ");
        rig.endPage();
        for ([_]*AsyncFetch{ last, ends }) |fetch_| fetch_.terminate();
        fetches.deinit();
        try server.endWith(&rig.browser);
    }
    try server.awaitLine("POST /last {}");
    for ([_]struct { []const u8, usize }{ .{ "OPTIONS /last ", 1 }, .{ "POST /last {}", 1 }, .{ "POST /other {}", 0 } }) |line| {
        try testing.expectEqual(line[1], server.count(line[0]));
    }
}

test "a page's process has the browser keep no more than Fetch lets a tab put off, and what it sent or gave up counts no more" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    // Fetch's 64 KiB for one origin; and requests as small as there are.
    const long = try testing.allocator.alloc(u8, 64 * 1024);
    defer testing.allocator.free(long);
    @memset(long, 'a');
    const url = "http://127.0.0.1:1/";
    for ([_]?[]const u8{ long, null }, [_]usize{ relay.most_later / (url.len + 64 * 1024), relay.most_later / 1024 }) |body, most| {
        const request: network.NetworkRequest = .{ .url = url, .method = "POST", .headers = &.{}, .body = body };
        const numbers = try testing.allocator.alloc(messages.Id, most + 20);
        defer testing.allocator.free(numbers);
        for (numbers) |*number| number.* = rig.channel.putOff(&request, null, 0);
        try testing.expectEqual(most, keptOf(&rig)[0]);
        for (numbers) |number| rig.channel.takeBack(number);
        try testing.expectEqual([2]usize{ 0, 0 }, keptOf(&rig));
    }
}
