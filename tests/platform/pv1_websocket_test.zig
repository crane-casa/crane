const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const give_up = @import("give_up");
const FullQueue = @import("loopback_listener").FullQueue;

fn pendingCancel(allocator: std.mem.Allocator) !void {
    const fields = [_]platform.Header{
        .{ .name = .from("Origin"), .value = .from("http://example.test") },
        .{ .name = .from("Sec-WebSocket-Protocol"), .value = .from("echo, chat") },
        .{ .name = .from("Cookie"), .value = .from("session=one") },
    };
    const socket = try platform.openWebSocket(allocator, &.{ .url = .from("ws://127.0.0.1:0/echo"), .headers = .from(&fields) });
    defer platform.releaseWebSocket(socket);
    // Cancel before the first poll: every handle/header is still owned exactly once.
}

test "WebSocket transport cancellation releases every partially allocated request" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, pendingCancel, .{});
}

test "WebSocket transport rejects injected headers and releases its setup" {
    const bad = [_]platform.Header{.{ .name = .from("Origin"), .value = .from("http://example.test\r\nInjected: yes") }};
    try std.testing.expectError(error.InvalidRequest, platform.openWebSocket(std.testing.allocator, &.{
        .url = .from("ws://127.0.0.1:0/echo"),
        .headers = .from(&bad),
    }));
}

// GitHub #2190: a page's socket to a host that drops what comes waited for as long as curl lets it, five minutes.
test "a WebSocket has the request's limit until it is connected" {
    // Only Linux drops the SYNs of a listener whose queue is full.
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var queue: FullQueue = undefined;
    try queue.open();
    defer queue.close();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "ws://127.0.0.1:{d}/echo", .{queue.port()});
    const socket = try platform.openWebSocket(std.testing.allocator, &.{ .url = .from(url), .connect_timeout_ms = 500 });
    defer platform.releaseWebSocket(socket);
    const waiting: give_up.Deadline = .default();
    const answer = while (true) {
        if (try platform.pollWebSocketHandshake(socket)) |answer| break answer;
        try waiting.check("the end of a socket whose limit is over");
        std.Io.sleep(std.testing.io, .fromMilliseconds(5), .awake) catch {};
    };
    try std.testing.expect(!answer.verified);
    try std.testing.expectEqual(platform.TransferOutcome.timed_out, platform.webSocketHandshakeText(socket).outcome);
}
