//! What the other end of a TCP connection has acknowledged
//! (src/platform/kit/curl/send_queue.zig): the question that decides whether
//! a POST may be sent again when its connection has ended (GitHub #1669). A
//! wrong answer in one direction makes a purchase twice, so where nothing can
//! be said there is no number.

const std = @import("std");
const testing = std.testing;
const c = std.c;
const give_up = @import("give_up");
const clock = @import("clock");
const kit = @import("kit_curl_share");
const unacknowledged = kit.send_queue.unacknowledged;

/// A connection over the loopback: `client` is the end that is asked about.
const Pair = struct {
    client: c.fd_t,
    server: c.fd_t,

    /// `room`: what the server's system takes before the server reads.
    fn open(room: ?c_int) !Pair {
        const listener = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
        if (listener < 0) return error.SocketFailed;
        defer _ = c.close(listener);
        if (room) |bytes| if (c.setsockopt(listener, c.SOL.SOCKET, c.SO.RCVBUF, &bytes, @sizeOf(c_int)) != 0) return error.SocketFailed;
        var address: c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
        var length: c.socklen_t = @sizeOf(c.sockaddr.in);
        if (c.bind(listener, @ptrCast(&address), length) != 0) return error.BindFailed;
        if (c.listen(listener, 1) != 0) return error.ListenFailed;
        if (c.getsockname(listener, @ptrCast(&address), &length) != 0) return error.SockNameFailed;
        const client = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
        if (client < 0) return error.SocketFailed;
        errdefer _ = c.close(client);
        if (c.connect(client, @ptrCast(&address), length) != 0) return error.ConnectFailed;
        const server = c.accept(listener, null, null);
        if (server < 0) return error.AcceptFailed;
        return .{ .client = client, .server = server };
    }

    fn give(self: Pair, bytes: []const u8) !void {
        if (c.send(self.client, bytes.ptr, bytes.len, 0) != bytes.len) return error.SendFailed;
    }

    /// As much as the connection takes; how much that was. (macOS heeds
    /// MSG_DONTWAIT only for a read, so the socket itself does not wait.)
    fn fill(self: Pair) !usize {
        const nonblock: c_int = @bitCast(@as(u32, @bitCast(c.O{ .NONBLOCK = true })));
        const flags = c.fcntl(self.client, c.F.GETFL);
        if (flags < 0 or c.fcntl(self.client, c.F.SETFL, flags | nonblock) != 0) return error.FcntlFailed;
        const block: [16 * 1024]u8 = @splat('x');
        var given: usize = 0;
        while (true) {
            const n = c.send(self.client, &block, block.len, 0);
            if (n <= 0) return given;
            given += @intCast(n);
        }
    }

    fn until(self: Pair, what: []const u8, comptime reached: fn (?u64) bool) !void {
        const deadline = give_up.Deadline.default();
        while (!reached(unacknowledged(self.client))) {
            try deadline.check(what);
            clock.sleep(std.time.ns_per_ms);
        }
    }
};

fn isNone(waiting: ?u64) bool {
    return if (waiting) |n| n == 0 else false;
}

fn isUnknown(waiting: ?u64) bool {
    return waiting == null;
}

test "what the other end has taken is acknowledged, read or not" {
    const pair = try Pair.open(null);
    defer _ = c.close(pair.client);
    defer _ = c.close(pair.server);
    try testing.expectEqual(@as(?u64, 0), unacknowledged(pair.client));
    try pair.give("POST /buy HTTP/1.1\r\n\r\n");
    try pair.until("the acknowledgement", isNone);
}

test "what the other end has no room for is not acknowledged, also when it has ended its side" {
    const pair = try Pair.open(4096);
    defer _ = c.close(pair.client);
    defer _ = c.close(pair.server);
    const given = try pair.fill();
    // The other end takes what it has room for, which it says in its own time.
    const deadline = give_up.Deadline.default();
    while (true) {
        const waiting = unacknowledged(pair.client) orelse return error.NothingSaid;
        try testing.expect(waiting > 0);
        if (waiting < given) break;
        try deadline.check("the first acknowledgement");
        clock.sleep(std.time.ns_per_ms);
    }
    if (c.shutdown(pair.server, c.SHUT.WR) != 0) return error.ShutdownFailed;
    // The end has come once a read says so (a read that has nothing yet
    // answers -1: the socket does not wait).
    var byte: [1]u8 = undefined;
    while (c.recv(pair.client, &byte, 1, 0) != 0) {
        try deadline.check("the end of the other side");
        clock.sleep(std.time.ns_per_ms);
    }
    try testing.expect((unacknowledged(pair.client) orelse return error.NothingSaid) > 0);
}

test "a connection that was reset says nothing" {
    const pair = try Pair.open(4096);
    defer _ = c.close(pair.client);
    _ = try pair.fill();
    // It closes with bytes that nobody read: that is a reset.
    _ = c.close(pair.server);
    try pair.until("the reset", isUnknown);
}

test "what is no connection says nothing" {
    const socket = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    try testing.expectEqual(@as(?u64, null), unacknowledged(socket));
    _ = c.close(socket);
    try testing.expectEqual(@as(?u64, null), unacknowledged(-1));
}
