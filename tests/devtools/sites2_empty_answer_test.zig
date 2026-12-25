//! What a client is told of a picture and a script of another site that are no picture and no script.
//!
//! Answered with an error status and nothing else, neither a type nor a body, as trackers and content networks answer (GitHub #1386): the
//! answer and its status, as in Chrome 160, and not that the browser blocked it (net::ERR_BLOCKED_BY_ORB). The page sees no difference:
//! `error` fires at both.
//!
//! Answered with a page or with JSON, which the browser does block (GitHub #1459): that the request failed, and no line of the log, where
//! Blink's FrameConsole::DidFailLoading leaves such answers out too. Every other failure is in both.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// `/` is a page of http://localhost with a picture and a script of http://127.0.0.1, another site, each at an address that ends in the
/// status that it is answered with; `/blocked` is one whose pictures and script are answered with a page or with JSON, and one of them not
/// at all.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            answer(stream, self.listener.port()) catch {};
            stream.close(testing.io);
        }
    }

    fn answer(stream: std.Io.net.Stream, port: u16) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        var output: [2048]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        const status = path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse return) + 1 ..];
        var body: [1024]u8 = undefined;
        if (std.mem.eql(u8, path, "/")) {
            const page = try std.fmt.bufPrint(&body, "<!doctype html><link rel=icon href='data:,'><script>said = []</script>" ++
                "<img src='http://127.0.0.1:{0d}/picture/404' onerror='said.push(1)'><img src='http://127.0.0.1:{0d}/picture/500' onerror='said.push(2)'>" ++
                "<script src='http://127.0.0.1:{0d}/script/403' onerror='said.push(3)'></script>", .{port});
            try answerWith(out, "200", "text/html", page);
        } else if (std.mem.eql(u8, path, "/blocked")) {
            const page = try std.fmt.bufPrint(&body, "<!doctype html><link rel=icon href='data:,'>" ++
                "<img src='http://127.0.0.1:{0d}/page/200'><img src='http://127.0.0.1:{0d}/page/404'><img src='http://127.0.0.1:{0d}/nothing'><script src='http://127.0.0.1:{0d}/json/200'></script>", .{port});
            try answerWith(out, "200", "text/html", page);
        } else if (std.mem.startsWith(u8, path, "/page/")) {
            try answerWith(out, status, "text/html", "<!doctype html><title>Not here</title><p>Not here</p>");
        } else if (std.mem.startsWith(u8, path, "/json/")) {
            try answerWith(out, status, "application/json", "{\"here\": false}");
        } else if (!std.mem.eql(u8, path, "/nothing")) {
            try out.print("HTTP/1.1 {s} Gone\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{status});
        }
        try out.flush();
    }

    fn answerWith(out: *std.Io.Writer, status: []const u8, content_type: []const u8, body: []const u8) !void {
        try out.print("HTTP/1.1 {s} So\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ status, content_type, body.len, body });
    }
};

test "a client is told the status of another site's empty answer, and not that the browser blocked it" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Network.enable", "{}");
    _ = try h.call("Log.enable", "{}");
    try h.load(try std.fmt.allocPrint(h.arena(), "http://localhost:{d}/", .{site.listener.port()}));

    const Told = struct { address: []const u8, status: i64 = 0, finished: bool = false, failed: ?[]const u8 = null };
    var told: std.StringArrayHashMapUnmanaged(Told) = .empty;
    var logged: std.ArrayList(u8) = .empty;
    for (h.seen.items) |parsed| {
        const method = (parsed.value.object.get("method") orelse continue).string;
        const params = (parsed.value.object.get("params") orelse continue).object;
        if (std.mem.eql(u8, method, "Log.entryAdded")) {
            try logged.print(h.arena(), "{s}\n", .{params.get("entry").?.object.get("text").?.string});
            continue;
        }
        if (!std.mem.startsWith(u8, method, "Network.")) continue;
        const id = (params.get("requestId") orelse continue).string;
        if (std.mem.eql(u8, method, "Network.requestWillBeSent")) {
            const address = params.get("request").?.object.get("url").?.string;
            if (std.mem.indexOf(u8, address, "127.0.0.1") != null) try told.put(h.arena(), id, .{ .address = address[std.mem.lastIndexOfScalar(u8, address, ':').? + 1 ..] });
            continue;
        }
        const of = told.getPtr(id) orelse continue;
        if (std.mem.eql(u8, method, "Network.responseReceived")) of.status = params.get("response").?.object.get("status").?.integer;
        if (std.mem.eql(u8, method, "Network.loadingFinished")) of.finished = true;
        if (std.mem.eql(u8, method, "Network.loadingFailed")) of.failed = params.get("errorText").?.string;
    }
    var said: std.ArrayList(u8) = .empty;
    for (told.values()) |t| try said.print(h.arena(), "{s} {d}{s} {s}\n", .{ t.address[std.mem.indexOfScalar(u8, t.address, '/').?..], t.status, if (t.finished) " finished" else "", t.failed orelse "" });
    try testing.expectEqualStrings("/picture/404 404 finished \n/picture/500 500 finished \n/script/403 403 finished \n", said.items);
    try testing.expect(std.mem.indexOf(u8, logged.items, "ORB") == null);
    // The page was told of each.
    const errors = (try h.call("Runtime.evaluate", "{\"expression\":\"said.sort().join()\"}")).object.get("result").?.object.get("value").?.string;
    try testing.expectEqualStrings("1,2,3", errors);
}

test "a client is told by no line of the log of an answer that the browser blocked, and by one of every other failure" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Network.enable", "{}");
    _ = try h.call("Log.enable", "{}");
    try h.load(try std.fmt.allocPrint(h.arena(), "http://localhost:{d}/blocked", .{site.listener.port()}));

    var addresses: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    var failed: std.ArrayList([]const u8) = .empty;
    var logged: std.ArrayList([]const u8) = .empty;
    for (h.seen.items) |parsed| {
        const method = (parsed.value.object.get("method") orelse continue).string;
        const params = (parsed.value.object.get("params") orelse continue).object;
        if (std.mem.eql(u8, method, "Network.requestWillBeSent")) try addresses.put(h.arena(), params.get("requestId").?.string, pathOf(params.get("request").?.object.get("url").?.string));
        if (std.mem.eql(u8, method, "Network.loadingFailed")) try failed.append(h.arena(), try std.fmt.allocPrint(h.arena(), "{s} {s}", .{ addresses.get(params.get("requestId").?.string).?, params.get("errorText").?.string }));
        if (std.mem.eql(u8, method, "Log.entryAdded")) {
            const entry = params.get("entry").?.object;
            try logged.append(h.arena(), try std.fmt.allocPrint(h.arena(), "{s} {s}", .{ pathOf((entry.get("url") orelse continue).string), entry.get("text").?.string }));
        }
    }
    for ([_]*std.ArrayList([]const u8){ &failed, &logged }) |list| std.mem.sort([]const u8, list.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    try testing.expectEqualStrings("/json/200 net::ERR_BLOCKED_BY_ORB\n/nothing net::ERR_EMPTY_RESPONSE\n/page/200 net::ERR_BLOCKED_BY_ORB\n/page/404 net::ERR_BLOCKED_BY_ORB", try std.mem.join(h.arena(), "\n", failed.items));
    try testing.expectEqualStrings("/nothing Failed to load resource: net::ERR_EMPTY_RESPONSE", try std.mem.join(h.arena(), "\n", logged.items));
}

fn pathOf(address: []const u8) []const u8 {
    const host = std.mem.indexOf(u8, address, "//") orelse return address;
    return address[std.mem.indexOfScalarPos(u8, address, host + 2, '/') orelse return address ..];
}
