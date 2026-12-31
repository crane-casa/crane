//! `Network.loadingFinished` counts what came over the network (GitHub #2209), the sizes and ends of a chunked body's chunks too: a client that watches how much a page loads was told less than came, by eight
//! bytes and more a chunk. The page's own `encodedBodySize` has the body alone, as Fetch has it.
//!
//! Chrome 160 (Playwright 1.66.1's page-network-sizes.spec.ts, "should have the correct responseBodySize for chunked request"): the same. Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const head = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nAccess-Control-Allow-Origin: *\r\nTiming-Allow-Origin: *\r\nConnection: close\r\n";
/// A body of 26 letters: in one piece, in three chunks, and in one with a trailer behind it.
const answers = [_]struct { path: []const u8, more: []const u8, body: []const u8 }{
    .{ .path = "/whole", .more = "Content-Length: 26\r\n\r\n", .body = letters },
    .{ .path = "/chunks", .more = "Transfer-Encoding: chunked\r\n\r\n", .body = "a\r\n" ++ letters[0..10] ++ "\r\n0f;of=it\r\n" ++ letters[10..25] ++ "\r\n1\r\nz\r\n0\r\n\r\n" },
    .{ .path = "/trailer", .more = "Trailer: x\r\nTransfer-Encoding: chunked\r\n\r\n", .body = "1a\r\n" ++ letters ++ "\r\n0\r\nx: y\r\n\r\n" },
};
const letters = "abcdefghijklmnopqrstuvwxyz";

const Server = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    fn start(self: *Server) !void {
        self.listener = try .open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Server) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn run(self: *Server) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            serve(stream) catch {};
        }
    }

    fn serve(stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const asked = reader.interface.buffered();
        for (answers) |answer| if (std.mem.startsWith(u8, asked["GET ".len..], answer.path)) {
            try writer.interface.print("{s}{s}{s}", .{ head, answer.more, answer.body });
        };
        try writer.interface.flush();
    }
};

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
};

test "a client hears how many bytes a chunked response was, chunk sizes and all, and the page how long its body is" {
    var server: Server = undefined;
    try server.start();
    defer server.stop();
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        _ = try page.ok("Network.enable", .{});
        for (answers) |answer| {
            errdefer std.debug.print("{s}, in a process of its own: {}\n", .{ answer.path, in_processes });
            const url = try page.format("http://127.0.0.1:{d}{s}", .{ server.listener.port(), answer.path });
            const from = fx.rec.log.items.len;
            try page.expect(letters, try page.format("fetch('{s}').then((r) => r.text())", .{url}));
            const asked = fx.rec.at(try page.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.request.url", .equals = url }}));
            const over = fx.rec.at(try page.hears("Network.loadingFinished", from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(asked, "params.requestId").? }}));
            const told: usize = switch (cdp.at(over, "params.encodedDataLength").?) {
                .integer => |n| @intCast(n),
                .float => |n| @intFromFloat(n),
                else => return error.NoNumber,
            };
            try testing.expectEqual(head.len + answer.more.len + answer.body.len, told);
            try page.expect("26", try page.format("String(performance.getEntriesByName('{s}')[0].encodedBodySize)", .{url}));
        }
    }
}
