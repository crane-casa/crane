//! A body in a content coding waits for its reader as any other does (src/fetch/network/scheduler.zig `max_buffered`): however much a coding makes of a few bytes, no more of it is there than the bound and a piece, and who
//! takes it gets all of it, to the last byte, and the error that may come behind it (src/fetch/content_coding/root.zig `Decoder.more`, src/fetch/network/curl_backend.zig `receiveBody`).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const clock = @import("clock");
const fetch = @import("fetch");
const network = fetch.network;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const most = network.scheduler.max_buffered;

/// A server whose every answer is `answer`.
const Server = struct {
    listener: LoopbackListener,
    answer: []const u8,
    thread: ?std.Thread = null,

    fn start(self: *Server, answer: []const u8) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .answer = answer };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Server) void {
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
    }

    fn serve(self: *Server) void {
        const io = testing.io;
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            var in: [4096]u8 = undefined;
            var reader = stream.reader(io, &in);
            while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) reader.interface.fillMore() catch break;
            var none: [0]u8 = .{};
            var writer = stream.writer(io, &none);
            writer.interface.writeAll(self.answer) catch {};
        }
    }
};

/// What a reader was given.
const Taken = struct {
    bytes: u64 = 0,
    others: u64 = 0,
    first_other: u8 = 0,
    ended: bool = false,
    err: ?network.NetworkError = null,

    fn head(_: ?*anyopaque, response: network.NetworkResponse) void {
        var own = response;
        own.deinit();
    }

    fn data(context: ?*anyopaque, bytes: []const u8) void {
        const self: *Taken = @ptrCast(@alignCast(context.?));
        self.bytes += bytes.len;
        // (Each body is zeros, and "end" behind them.)
        for (bytes) |byte| if (byte != 0) {
            if (self.others == 0) self.first_other = byte;
            self.others += 1;
        };
    }

    fn end(context: ?*anyopaque, result: network.NetworkError!void) void {
        const self: *Taken = @ptrCast(@alignCast(context.?));
        self.ended = true;
        result catch |err| {
            self.err = err;
        };
    }
};

fn isFull(exchange: *network.scheduler.Exchange) bool {
    std.Io.Threaded.mutexLockUncancelable(&exchange.mutex);
    defer std.Io.Threaded.mutexUnlock(&exchange.mutex);
    return exchange.buffer_full;
}

fn waiting(exchange: *network.scheduler.Exchange) usize {
    std.Io.Threaded.mutexLockUncancelable(&exchange.mutex);
    defer std.Io.Threaded.mutexUnlock(&exchange.mutex);
    return exchange.body_len;
}

const Body = struct {
    coding: []const u8,
    bytes: []const u8,
    /// Zeros, and then "end".
    len: u64,
    err: ?network.NetworkError = null,
};

fn take(body: *const Body) !void {
    const gpa = testing.allocator;
    const answer = try std.fmt.allocPrint(gpa, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.coding, body.bytes.len, body.bytes });
    defer gpa.free(answer);
    var server: Server = undefined;
    try server.start(answer);
    defer server.stop();
    var context: network.NetworkContext = .init(gpa);
    defer context.deinit();
    var scheduler: network.NetworkScheduler = .init(gpa);
    defer scheduler.deinit();
    var buffer: [64]u8 = undefined;
    const request: network.NetworkRequest = .{ .url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{server.listener.port()}), .method = "GET", .headers = &.{}, .body = null };
    var taken: Taken = .{};
    const job = try scheduler.startStreaming(gpa, &request, &.{ .network = &context }, .{ .context = &taken, .head = Taken.head, .data = Taken.data, .end = Taken.end });
    const deadline: give_up.Deadline = .default();
    while (!isFull(job.exchange)) {
        try deadline.check("the bound");
        clock.sleep(std.time.ns_per_ms / 2);
    }
    // A piece of a decoder's beyond the bound at most, now and when somebody takes some of it.
    var longest = waiting(job.exchange);
    try testing.expect(longest >= most);
    while (!taken.ended) {
        try deadline.check("the end of the body");
        _ = scheduler.pump();
        if (taken.ended) break;
        longest = @max(longest, waiting(job.exchange));
        scheduler.waitForSockets(5);
    }
    if (longest >= most + 1024 * 1024) {
        std.debug.print("{s}: {d} bytes waited\n", .{ body.coding, longest });
        return error.TooMuch;
    }
    try testing.expectEqual(body.err, taken.err);
    if (body.err != null) return;
    try testing.expectEqual(body.len, taken.bytes);
    try testing.expectEqual(3, taken.others);
    try testing.expectEqual('e', taken.first_other);
}

/// `unit` so many times over, between `before` and `after`. OWNED.
fn repeated(before: []const u8, unit: []const u8, count: usize, after: []const u8) ![]u8 {
    const out = try testing.allocator.alloc(u8, before.len + unit.len * count + after.len);
    @memcpy(out[0..before.len], before);
    for (0..count) |i| @memcpy(out[before.len + i * unit.len ..][0..unit.len], unit);
    @memcpy(out[out.len - after.len ..], after);
    return out;
}

// A frame of `count` blocks of 128 KB, each of them one zero repeated, and a last one that is "end" as it stands (RFC 8878 3.1.1.2).
const zstd_head = "\x28\xb5\x2f\xfd\x00\x58";
const zstd_zeros = "\x02\x00\x10\x00";
const zstd_end = "\x19\x00\x00end";

test "zstd" {
    const bytes = try repeated(zstd_head, zstd_zeros, 512, zstd_end);
    defer testing.allocator.free(bytes);
    try take(&.{ .coding = "zstd", .bytes = bytes, .len = (64 << 20) + 3 });
}

test "zstd that ends in something else" {
    const bytes = try repeated(zstd_head, zstd_zeros, 512, "\x07\x00\x00end");
    defer testing.allocator.free(bytes);
    try take(&.{ .coding = "zstd", .bytes = bytes, .len = 0, .err = error.ContentDecodingFailed });
}

// Thirteen bytes again and again are eight copies of 258 zeros each (RFC 1951 3.2.6), in one block behind a first zero.
const deflate_zeros = "\x18\x05\xa3\x60\x14\x8c\x82\x51\x30\x0a\x46\xc1\x28";
const deflate_end = "\x48\xcd\x4b\x01\x00";

test "gzip" {
    const bytes = try repeated("\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x63", deflate_zeros, 4096, deflate_end ++ "\x00\x00\x00\x00\x00\x00\x00\x00");
    defer testing.allocator.free(bytes);
    try take(&.{ .coding = "gzip", .bytes = bytes, .len = 8_454_148 });
}

test "deflate" {
    const bytes = try repeated("\x63", deflate_zeros, 4096, deflate_end);
    defer testing.allocator.free(bytes);
    try take(&.{ .coding = "deflate", .bytes = bytes, .len = 8_454_148 });
}

test "brotli" {
    // (What brotli's own program makes of 64 MB of zeros and "end".)
    const bytes = "\xcf\xff\xff\x7f\xf8\x27\x00\xe2\xb1\x40\x20\xf7\xfe\x9f\xff\xff\xff\xf0\x4f\x00\xc4\x61\x01\x80\xee\xfd\x3f\xff\xff\xff\xe1\x9f\x00\x88\xc3\x22\x00\xdd\xfb\x7f\xfe\xff\xff\xc3\x3f\x01\x10\x87\x05\x00\xba\xf7\xff\x10\x00\x08\x65\x6e\x64\x03";
    try take(&.{ .coding = "br", .bytes = bytes, .len = (64 << 20) + 3 });
}

test "gzip, and zstd in it" {
    // Stored blocks are all that holds the second coding's bytes.
    const inner = try repeated(zstd_head, zstd_zeros, 512, zstd_end);
    defer testing.allocator.free(inner);
    const len: u16 = @intCast(inner.len);
    var head = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x01\x00\x00\x00\x00".*;
    std.mem.writeInt(u16, head[11..13], len, .little);
    std.mem.writeInt(u16, head[13..15], ~len, .little);
    const bytes = try repeated(&head, inner, 1, &@as([8]u8, @splat(0)));
    defer testing.allocator.free(bytes);
    try take(&.{ .coding = "zstd, gzip", .bytes = bytes, .len = (64 << 20) + 3 });
}
