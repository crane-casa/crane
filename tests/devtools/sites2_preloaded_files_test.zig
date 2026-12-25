//! What a client is told of the files that a page preloads, and of those that the parser asks for ahead of a script that holds it up
//! (GitHub #1410): one request for each, as the server is asked once and as Chrome 160 tells. The element that takes the answer of such
//! a request makes none of its own (Fetch, "fetch" step 11).
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const page = "<!doctype html><title>x</title><link rel=icon href='data:,'><link rel=preload as=script href=linked.js><link rel=preload as=image href=linked.gif>" ++
    "<script src=first.js></script><script src=second.js></script><link rel=stylesheet href=a.css><img src=b.gif><script src=gone.js></script>" ++
    "<script src=linked.js></script><img src=linked.gif>";
const files = [_][]const u8{ "a.css", "b.gif", "first.js", "gone.js", "linked.gif", "linked.js", "second.js" };

const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    /// How often each of `files` was asked for.
    asked: [files.len]std.atomic.Value(u32) = @splat(.init(0)),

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
            self.answer(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        const name = path[1..];
        for (files, &self.asked) |file, *n| if (std.mem.eql(u8, file, name)) {
            _ = n.fetchAdd(1, .acq_rel);
        };
        const gone = std.mem.eql(u8, name, "gone.js");
        const kind = if (name.len == 0) "text/html" else if (std.mem.endsWith(u8, name, ".js")) "text/javascript" else if (std.mem.endsWith(u8, name, ".css")) "text/css" else "image/gif";
        const body = if (name.len == 0) page else if (std.mem.eql(u8, kind, "image/gif")) "GIF89a\x01\x00\x01\x00\x80\x00\x00\xff\xff\xff\x00\x00\x00!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;" else "/* */";
        var output: [2048]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        try out.print("HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (gone) "404 Not Found" else "200 OK", kind, body.len, body });
        try out.flush();
    }
};

test "a client is told of one request for a file that the page preloads or the parser asks for ahead, as the server is asked once" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    _ = try h.call("Network.enable", "{}");
    _ = try h.call("Log.enable", "{}");
    try h.load(try std.fmt.allocPrint(h.arena(), "http://127.0.0.1:{d}/", .{site.listener.port()}));

    // For each file: the requests, the answers, the ends that a client is told of, and the lines in the log.
    var told: [files.len][4]u32 = @splat(@splat(0));
    var ids: std.StringHashMapUnmanaged(usize) = .empty;
    for (h.seen.items) |parsed| {
        const method = (parsed.value.object.get("method") orelse continue).string;
        const params = (parsed.value.object.get("params") orelse continue).object;
        if (std.mem.eql(u8, method, "Log.entryAdded")) {
            const address = (params.get("entry").?.object.get("url") orelse continue).string;
            for (files, &told) |file, *t| if (std.mem.endsWith(u8, address, file)) {
                t[3] += 1;
            };
            continue;
        }
        if (!std.mem.startsWith(u8, method, "Network.")) continue;
        const id = (params.get("requestId") orelse continue).string;
        if (std.mem.eql(u8, method, "Network.requestWillBeSent")) {
            const address = params.get("request").?.object.get("url").?.string;
            for (files, &told, 0..) |file, *t, i| if (std.mem.endsWith(u8, address, file)) {
                t[0] += 1;
                try ids.put(h.arena(), id, i);
            };
            continue;
        }
        const of = &told[ids.get(id) orelse continue];
        if (std.mem.eql(u8, method, "Network.responseReceived")) of[1] += 1;
        if (std.mem.eql(u8, method, "Network.loadingFinished") or std.mem.eql(u8, method, "Network.loadingFailed")) of[2] += 1;
    }
    var want: std.ArrayList(u8) = .empty;
    var found: std.ArrayList(u8) = .empty;
    for (files, told, &site.asked) |file, t, *asked| {
        try want.print(h.arena(), "{s}: asked 1, told of 1 1 1, logged {d}\n", .{ file, @intFromBool(std.mem.eql(u8, file, "gone.js")) });
        try found.print(h.arena(), "{s}: asked {d}, told of {d} {d} {d}, logged {d}\n", .{ file, asked.load(.acquire), t[0], t[1], t[2], t[3] });
    }
    try testing.expectEqualStrings(want.items, found.items);
}
