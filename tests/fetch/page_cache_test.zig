//! The HTTP cache of a page's process is the browser's (src/fetch/network/relay_cache.zig; GitHub #691): the page asks for every request, and what a stored response answers never
//! reaches the network. The page's process keeps none of it. A fetch gives what it gives in one process (hc1_fetch_job_cache_test.zig, orb1_fetch_job_test.zig).

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const network = fetch.network;
const InternalRequest = fetch.internal.InternalRequest;
const Rig = @import("page_network_rig").Rig;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const allocator = testing.allocator;

/// A server that counts, and answers by the path.
const Server = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    requests: std.atomic.Value(u32) = .init(0),
    /// The last request's head: read once its answer is there.
    head: [4096]u8 = undefined,
    head_len: usize = 0,

    const Answer = struct { status: []const u8 = "200 OK", fields: []const u8 = "", body: []const u8 = "" };

    const big = blk: {
        @setEvalBranchQuota(20_000);
        var bytes: [8192]u8 = undefined;
        for (&bytes, 0..) |*byte, i| byte.* = @truncate(i *% 31 +% (i >> 8));
        break :blk bytes;
    };
    const big_times = 640;

    fn answerTo(path: []const u8, is_conditional: bool) Answer {
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(path, "/fresh")) return .{ .fields = "Cache-Control: max-age=600\r\nX-Is: first\r\nSet-Cookie: once=1\r\n", .body = "fresh" };
        if (is(path, "/checked")) return if (is_conditional)
            .{ .status = "304 Not Modified", .fields = "ETag: \"v1\"\r\nX-Is: second\r\nSet-Cookie: again=1\r\n" }
        else
            .{ .fields = "Cache-Control: no-cache\r\nETag: \"v1\"\r\nX-Is: first\r\n", .body = "checked" };
        if (is(path, "/vary")) return .{ .fields = "Cache-Control: max-age=600\r\nVary: Cookie\r\n", .body = "vary" };
        if (is(path, "/none")) return .{ .fields = "Cache-Control: no-store\r\n", .body = "none" };
        if (is(path, "/html")) return .{ .fields = "Cache-Control: max-age=600\r\nContent-Type: text/html\r\n", .body = "<!DOCTYPE html><title>secret</title>" };
        if (is(path, "/script")) return .{ .fields = "Cache-Control: max-age=600\r\nContent-Type: text/javascript\r\n", .body = "f()" };
        return .{ .status = "404 Not Found" };
    }

    fn start(self: *Server) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Server) void {
        self.listener.stop();
        if (self.thread) |thread| thread.join();
        self.listener.close();
    }

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(self: *Server, stream: std.Io.net.Stream) !void {
        var in_buf: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &in_buf);
        const in = &reader.interface;
        const end = while (true) {
            if (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n")) |at| break at + 4;
            try in.fillMore();
        };
        @memcpy(self.head[0..end], in.buffered()[0..end]);
        self.head_len = end;
        _ = self.requests.fetchAdd(1, .release);
        const head = self.head[0..end];
        const from = std.mem.indexOfScalar(u8, head, ' ').? + 1;
        const path = head[from..][0..std.mem.indexOfScalar(u8, head[from..], ' ').?];
        var out_buf: [8192]u8 = undefined;
        var writer = stream.writer(testing.io, &out_buf);
        const out = &writer.interface;
        if (std.mem.eql(u8, path, "/big")) {
            try out.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nCache-Control: max-age=600\r\nConnection: close\r\n\r\n", .{big.len * big_times});
            for (0..big_times) |_| try out.writeAll(&big);
        } else {
            const says = answerTo(path, std.mem.indexOf(u8, head, "\r\nIf-None-Match: \"v1\"") != null);
            try out.print("HTTP/1.1 {s}\r\n", .{says.status});
            if (!std.mem.startsWith(u8, says.status, "304")) try out.print("Content-Length: {d}\r\n", .{says.body.len});
            try out.print("Connection: close\r\n{s}\r\n{s}", .{ says.fields, says.body });
        }
        try out.flush();
    }

    fn count(self: *Server) u32 {
        return self.requests.load(.acquire);
    }

    fn saw(self: *Server, text: []const u8) bool {
        return std.mem.indexOf(u8, self.head[0..self.head_len], text) != null;
    }
};

const Fixture = struct {
    server: Server,
    rig: Rig,

    fn init(self: *Fixture) !void {
        try self.server.start();
        errdefer self.server.stop();
        try self.rig.init(.{});
    }

    fn deinit(self: *Fixture) void {
        self.rig.deinit();
        self.server.stop();
    }

    fn request(self: *Fixture, path: []const u8) !*InternalRequest {
        var url_buf: [64]u8 = undefined;
        const made = try InternalRequest.init(allocator, try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}{s}", .{ self.server.listener.port(), path }));
        errdefer made.deinit();
        try made.setOrigin("http://a.test");
        made.network = &self.rig.page;
        made.cookie_jar = &self.rig.no_jar;
        made.credentials_mode = .include;
        made.network_partition_key = try allocator.dupe(u8, "http://a.test");
        // (As a client of the browser reads: nothing is checked of its response but what these tests check.)
        made.mode = .navigate;
        return made;
    }

    /// `asked`'s response, on a thread that waits; `asked` goes.
    fn fetchWith(_: *Fixture, asked: *InternalRequest) !*fetch.internal.InternalResponse {
        defer asked.deinit();
        var result = try fetch.algorithms.fetch(allocator, asked, .{});
        result.timing_info.deinit();
        return result.response;
    }

    fn expect(self: *Fixture, asked: *InternalRequest, body: []const u8, state: fetch.internal.response.CacheState) !void {
        const response = try self.fetchWith(asked);
        defer response.deinit();
        try testing.expectEqual(200, response.status);
        try testing.expectEqualStrings(body, response.body.?.getBytes());
        try testing.expectEqual(state, response.cache_state);
    }
};

test "a fresh stored response answers a page's second request, and the page's process has nothing of it" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    try its.expect(try its.request("/fresh"), "fresh", .local);
    try testing.expectEqual(1, its.server.count());
    try testing.expectEqual(1, its.rig.browser.http_cache.?.entryCount());
    try testing.expectEqual(null, its.rig.page.http_cache);
    // Below another site at the top there is none; nor for a request without credentials.
    const elsewhere = try its.request("/fresh");
    allocator.free(elsewhere.network_partition_key.?);
    elsewhere.network_partition_key = try allocator.dupe(u8, "http://b.test");
    try its.expect(elsewhere, "fresh", .empty);
    const anonymous = try its.request("/fresh");
    anonymous.credentials_mode = .omit;
    try its.expect(anonymous, "fresh", .empty);
    try testing.expectEqual(3, its.server.count());
    // What may not be stored is not.
    for (0..2) |_| try its.expect(try its.request("/none"), "none", .empty);
    try testing.expectEqual(5, its.server.count());
    // And one that asks for no stored response gets none.
    const anew = try its.request("/fresh");
    anew.cache_mode = .reload;
    try its.expect(anew, "fresh", .empty);
    try testing.expectEqual(6, its.server.count());
}

test "a stored response that has to be checked is, with what the browser's process kept of it" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/checked"), "checked", .empty);
    const response = try its.fetchWith(try its.request("/checked"));
    defer response.deinit();
    try testing.expectEqual(2, its.server.count());
    try testing.expect(its.server.saw("\r\nIf-None-Match: \"v1\"\r\n"));
    try testing.expectEqual(200, response.status);
    try testing.expectEqual(.validated, response.cache_state);
    try testing.expectEqualStrings("checked", response.body.?.getBytes());
    // The stored one's header list, updated by the 304's, whose cookie is kept.
    try testing.expectEqualStrings("second", response.header_list.getFirstValue("X-Is").?);
    try testing.expectEqualStrings("no-cache", response.header_list.getFirstValue("Cache-Control").?);
    try testing.expect(!response.header_list.contains("Set-Cookie"));
    try testing.expectEqual(1, its.rig.jar.count());
}

test "a stored body that is longer than may be under way arrives whole" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    for ([_]fetch.internal.response.CacheState{ .empty, .local }) |state| {
        const response = try its.fetchWith(try its.request("/big"));
        defer response.deinit();
        try testing.expectEqual(state, response.cache_state);
        const body = response.body.?.getBytes();
        try testing.expectEqual(Server.big.len * Server.big_times, body.len);
        var at: usize = 0;
        while (at < body.len) : (at += Server.big.len) try testing.expect(std.mem.eql(u8, &Server.big, body[at..][0..Server.big.len]));
    }
    try testing.expectEqual(1, its.server.count());
}

test "only-if-cached asks no server" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    const before = try its.request("/fresh");
    before.cache_mode = .only_if_cached;
    const failed = try its.fetchWith(before);
    defer failed.deinit();
    try testing.expectEqual(.@"error", failed.response_type);
    try testing.expectEqual(0, its.server.count());
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    const after = try its.request("/fresh");
    after.cache_mode = .only_if_cached;
    try its.expect(after, "fresh", .local);
    try testing.expectEqual(1, its.server.count());
}

test "a request that may change what is stored makes it go" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    const post = try its.request("/fresh");
    try post.setMethod("POST");
    try its.expect(post, "fresh", .empty);
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    try testing.expectEqual(3, its.server.count());
}

test "a response that varies by the cookies is stored for those that the browser's process sent" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    try its.expect(try its.request("/vary"), "vary", .empty);
    try its.expect(try its.request("/vary"), "vary", .local);
    // (It sets one.)
    try its.expect(try its.request("/fresh"), "fresh", .empty);
    try its.expect(try its.request("/vary"), "vary", .empty);
    try testing.expect(its.server.saw("\r\nCookie: once=1\r\n"));
    try its.expect(try its.request("/vary"), "vary", .local);
    try testing.expectEqual(3, its.server.count());
}

test "a response that its page may not have is not stored either" {
    var its: Fixture = undefined;
    try its.init();
    defer its.deinit();
    // Another site's, by a request that may not read it: opaque-response blocking.
    for ([_][]const u8{ "/html", "/script" }, [_]bool{ false, true }) |path, is_kept| {
        const before = its.server.count();
        for (0..2) |_| {
            const asked = try its.request(path);
            asked.mode = .no_cors;
            asked.destination = .script;
            const response = try its.fetchWith(asked);
            defer response.deinit();
            try testing.expectEqual(!is_kept, response.response_type == .@"error");
        }
        try testing.expectEqual(@as(u32, if (is_kept) 1 else 2), its.server.count() - before);
    }
    try testing.expectEqual(1, its.rig.browser.http_cache.?.entryCount());
}
