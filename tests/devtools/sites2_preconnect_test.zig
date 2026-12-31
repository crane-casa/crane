//! A page's link to preconnect asks a server for a connection, and a client that decides itself what becomes of each request (Fetch.enable) is not asked about
//! one: no request, no event. Nothing goes to the server then, before the client says so (src/fetch/algorithms/early_connection.zig); and nothing where the
//! client blocks the address or has the network off.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Fixture = @import("f3_worker_fixture.zig").Fixture;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const Server = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    accepted: std.atomic.Value(u32) = .init(0),

    fn start(self: *Server) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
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
            _ = self.accepted.fetchAdd(1, .acq_rel);
            stream.close(testing.io);
        }
    }

    fn untilAccepted(self: *const Server, wanted: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (self.accepted.load(.acquire) != wanted) {
            if (!waiting.on("the connection")) return testing.expectEqual(wanted, self.accepted.load(.acquire));
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }
};

test "a client that decides about requests, blocks an address or has the network off keeps a page's connections ahead from being made" {
    var fx = try Fixture.open(testing.allocator, .{});
    defer fx.close();
    var kept: Server = undefined;
    try kept.start();
    defer kept.stop();

    var buffer: [512]u8 = undefined;
    const link = struct {
        fn append(fixture: *Fixture, server: *const Server) !void {
            var source: [256]u8 = undefined;
            testing.allocator.free(try fixture.evaluate(try std.fmt.bufPrint(&source, "{{ const hint = document.createElement('link'); hint.rel = 'preconnect'; hint.href = 'http://127.0.0.1:{d}/'; document.head.append(hint); 1 }}", .{server.listener.port()})));
        }
    };
    const session = fx.page_session;
    const block = try std.fmt.bufPrint(&buffer, "{{\"urls\":[\"127.0.0.1:{d}/\"]}}", .{kept.listener.port()});
    try fx.ok("Network.enable", "{}", session);
    const offline = "{\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}";
    const online = "{\"offline\":false,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}";
    for ([_][2][2][]const u8{
        .{ .{ "Fetch.enable", "{}" }, .{ "Fetch.disable", "{}" } },
        .{ .{ "Network.setBlockedURLs", block }, .{ "Network.setBlockedURLs", "{\"urls\":[]}" } },
        .{ .{ "Network.emulateNetworkConditions", offline }, .{ "Network.emulateNetworkConditions", online } },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0][0]});
        // A server for each: of a connection that is still on its way to a server, though that has taken it, a page needs no other
        // (src/fetch/network/scheduler.zig; GitHub #2347).
        var made: Server = undefined;
        try made.start();
        defer made.stop();
        try fx.ok(row[0][0], row[0][1], session);
        try link.append(&fx, &kept);
        try fx.ok(row[1][0], row[1][1], session);
        try link.append(&fx, &made);
        try made.untilAccepted(1);
        // (The other came first, and would have been made by now.)
        try testing.expectEqual(@as(u32, 0), kept.accepted.load(.acquire));
    }
}
