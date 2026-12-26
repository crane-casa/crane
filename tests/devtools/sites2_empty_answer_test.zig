//! What a client is told of a picture and a script of another site that are answered with an error status and nothing else, neither a
//! type nor a body, as trackers and content networks answer (GitHub #1386): the answer and its status, as in Chrome 160, and not that
//! the browser blocked it (net::ERR_BLOCKED_BY_ORB). The page sees no difference: `error` fires at both.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// `/` is a page of http://localhost with a picture and a script of http://127.0.0.1, another site, each at an address that ends in the
/// status that it is answered with.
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
        if (std.mem.eql(u8, path, "/")) {
            var body: [1024]u8 = undefined;
            const page = try std.fmt.bufPrint(&body, "<!doctype html><link rel=icon href='data:,'><script>said = []</script>" ++
                "<img src='http://127.0.0.1:{0d}/picture/404' onerror='said.push(1)'><img src='http://127.0.0.1:{0d}/picture/500' onerror='said.push(2)'>" ++
                "<script src='http://127.0.0.1:{0d}/script/403' onerror='said.push(3)'></script>", .{port});
            try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ page.len, page });
        } else {
            const status = path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse return) + 1 ..];
            try out.print("HTTP/1.1 {s} Gone\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{status});
        }
        try out.flush();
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
