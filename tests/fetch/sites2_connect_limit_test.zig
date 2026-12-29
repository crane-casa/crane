//! What the limit of a connection is of (GitHub #2190, [ruling sites2-36]): until there is one, for all of a server's addresses together. A TLS handshake has its own.
//!
//! The limits here are short ones that a request brings. Which of two transfers ends first says which limit ended it, so that no test asks how long something took.
//! A server that drops what comes is a listener whose queue is full, on Linux only (`FullQueue`).
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const fetch = @import("fetch");
const kit_curl = @import("kit_curl_share");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const FullQueue = @import("loopback_listener").FullQueue;
const dns = @import("dns1_resolver_test.zig");
const network = fetch.network;
const NetworkScheduler = network.NetworkScheduler;
const NetworkError = network.NetworkError;

/// The transfers of a test, in the order in which they ended.
const Ends = struct {
    names: [16]u8 = undefined,
    errors: [16]?NetworkError = @splat(null),
    len: usize = 0,

    /// What is told of one transfer.
    const Transfer = struct {
        ends: *Ends,
        name: u8,

        fn record(context: ?*anyopaque, result: NetworkError!network.NetworkResponse) void {
            const self: *Transfer = @ptrCast(@alignCast(context.?));
            const ends = self.ends;
            ends.names[ends.len] = self.name;
            if (result) |answer| {
                var response = answer;
                response.deinit();
            } else |err| ends.errors[ends.len] = err;
            ends.len += 1;
        }
    };

    fn waitFor(self: *const Ends, scheduler: *NetworkScheduler, count: usize) !void {
        const waiting: give_up.Deadline = .default();
        while (self.len < count) {
            try waiting.check("the end of a transfer whose limit is over");
            _ = scheduler.pump();
            scheduler.waitForSockets(5);
        }
    }
};

fn request(url: []const u8, connect_ms: u32, handshake_ms: u32) network.NetworkRequest {
    return .{ .url = url, .method = "GET", .headers = &.{}, .body = null, .connect_timeout_ms = connect_ms, .tls_handshake_timeout_ms = handshake_ms };
}

test "a TLS handshake that has begun has its own limit, and not what is left of the connection's" {
    if (!kit_curl.options.handshakes_observed) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    // The system connects whoever comes, and nobody reads what they say.
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(testing.io, .{ .reuse_address = true });
    defer server.deinit(testing.io);
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "https://127.0.0.1:{d}/", .{server.socket.address.getPort()});

    var ends: Ends = .{};
    var long: Ends.Transfer = .{ .ends = &ends, .name = 'l' };
    var short: Ends.Transfer = .{ .ends = &ends, .name = 's' };
    // Its connection's limit is long over when the other's handshake ends.
    _ = try scheduler.start(testing.allocator, &request(url, 400, 4_000), &.{}, Ends.Transfer.record, &long);
    _ = try scheduler.start(testing.allocator, &request(url, 60_000, 1_500), &.{}, Ends.Transfer.record, &short);
    try ends.waitFor(&scheduler, 2);
    try testing.expectEqualStrings("sl", ends.names[0..2]);
    for (ends.errors[0..2]) |err| try testing.expectEqual(@as(?NetworkError, NetworkError.RequestTimeout), err);
}

test "all addresses of a server have one limit together" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    var queue: FullQueue = undefined;
    try queue.openOn(.unspecified(0));
    defer queue.close();
    try dns.stub.begin(dns.Stub.default_cap_ms);
    defer dns.stub.end();
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();
    var buffers: [2][64]u8 = undefined;
    const three = try std.fmt.bufPrint(&buffers[0], "http://{s}:{d}/", .{ dns.three_addresses_name, queue.port() });
    const one = try std.fmt.bufPrint(&buffers[1], "http://127.0.0.1:{d}/", .{queue.port()});

    var ends: Ends = .{};
    var of_three: Ends.Transfer = .{ .ends = &ends, .name = '3' };
    var of_one: Ends.Transfer = .{ .ends = &ends, .name = '1' };
    // Twice the limit, which three limits one after the other would be over.
    _ = try scheduler.start(testing.allocator, &request(three, 1_500, 0), &.{ .proxy = .{ .url = "" } }, Ends.Transfer.record, &of_three);
    _ = try scheduler.start(testing.allocator, &request(one, 3_000, 0), &.{ .proxy = .{ .url = "" } }, Ends.Transfer.record, &of_one);
    try ends.waitFor(&scheduler, 2);
    try testing.expectEqualStrings("31", ends.names[0..2]);
    for (ends.errors[0..2]) |err| try testing.expectEqual(@as(?NetworkError, NetworkError.RequestTimeout), err);
}

/// Answers whoever comes to 127.0.0.2.
const Second = struct {
    listener: LoopbackListener,

    fn run(self: *Second) void {
        while (self.listener.accept()) |stream| answer(stream) catch {};
    }

    fn answer(stream: std.Io.net.Stream) !void {
        const io = testing.io;
        defer stream.close(io);
        var in: [2048]u8 = undefined;
        var reader = stream.reader(io, &in);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var out: [0]u8 = .{};
        var writer = stream.writer(io, &out);
        try writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
    }
};

test "the next address of a server is asked while the last one says nothing" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    var queue: FullQueue = undefined;
    try queue.open();
    defer queue.close();
    var second: Second = .{ .listener = try .open(.{ .address = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 2 }, .port = queue.port() } } }) };
    defer second.listener.close();
    const thread = try std.Thread.spawn(.{}, Second.run, .{&second});
    defer {
        second.listener.stop();
        thread.join();
    }
    try dns.stub.begin(dns.Stub.default_cap_ms);
    defer dns.stub.end();
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();
    var buffers: [2][64]u8 = undefined;
    const three = try std.fmt.bufPrint(&buffers[0], "http://{s}:{d}/", .{ dns.three_addresses_name, queue.port() });
    const one = try std.fmt.bufPrint(&buffers[1], "http://127.0.0.1:{d}/", .{queue.port()});

    var ends: Ends = .{};
    var of_three: Ends.Transfer = .{ .ends = &ends, .name = '3' };
    var of_one: Ends.Transfer = .{ .ends = &ends, .name = '1' };
    // The same limit for both: the first address alone would take all of it.
    _ = try scheduler.start(testing.allocator, &request(one, 3_000, 0), &.{ .proxy = .{ .url = "" } }, Ends.Transfer.record, &of_one);
    _ = try scheduler.start(testing.allocator, &request(three, 3_000, 0), &.{ .proxy = .{ .url = "" } }, Ends.Transfer.record, &of_three);
    try ends.waitFor(&scheduler, 1);
    try testing.expectEqualStrings("3", ends.names[0..1]);
    try testing.expectEqual(@as(?NetworkError, null), ends.errors[0]);
    try ends.waitFor(&scheduler, 2);
}

test "who waits for its turn at a server that takes no connection waits no second limit" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    try network.globalInit();
    defer network.globalCleanup();
    var queue: FullQueue = undefined;
    try queue.openOn(.unspecified(0));
    defer queue.close();
    var context = network.NetworkContext.init(testing.allocator);
    defer context.deinit();
    const route: network.Route = .{ .proxy = .{ .url = "" }, .network = &context };
    var scheduler = NetworkScheduler.init(testing.allocator);
    defer scheduler.deinit();
    var buffers: [2][64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffers[0], "http://127.0.0.1:{d}/", .{queue.port()});
    const elsewhere = try std.fmt.bufPrint(&buffers[1], "http://127.0.0.2:{d}/", .{queue.port()});

    var ends: Ends = .{};
    var of_one: [10]Ends.Transfer = @splat(.{ .ends = &ends, .name = '1' });
    var other: Ends.Transfer = .{ .ends = &ends, .name = '2' };
    // Six connect, and four wait for one of those to be over. The other server's limit is as long as one and a half of theirs.
    for (&of_one) |*transfer| _ = try scheduler.start(testing.allocator, &request(url, 2_000, 0), &route, Ends.Transfer.record, transfer);
    try testing.expectEqual(@as(usize, 4), scheduler.waitingForSlot());
    _ = try scheduler.start(testing.allocator, &request(elsewhere, 3_000, 0), &route, Ends.Transfer.record, &other);
    try ends.waitFor(&scheduler, 11);
    try testing.expectEqualStrings("11111111112", ends.names[0..11]);
    for (ends.errors[0..11]) |err| try testing.expectEqual(@as(?NetworkError, NetworkError.RequestTimeout), err);
}
