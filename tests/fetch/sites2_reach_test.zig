//! What a request may not reach hears nothing of it (Local Network Access 3.1.1 "Local Network Access check"; GitHub #2057): the address is asked about
//! before a socket is opened to it, so that nobody waits for a machine that he may not talk to, that machine sees no connection, and a page
//! cannot tell by the time it takes whether there is one. What a page is told is tests/html/parse2_local_network_test.zig's.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const network = @import("fetch").network;
const address_space = network.address_space;
const NetworkError = network.NetworkError;
const NetworkResponse = network.NetworkResponse;
const KeepAliveServer = @import("keep_alive_server.zig").KeepAliveServer;
const RefusingPort = @import("loopback_listener").RefusingPort;
const kit = @import("kit_curl_share");

const Agent = struct {
    context: network.NetworkContext,
    scheduler: network.NetworkScheduler,

    fn start(self: *Agent, overrides: []const u8) !void {
        try network.globalInit();
        errdefer network.globalCleanup();
        self.context = .init(testing.allocator);
        errdefer self.context.deinit();
        try self.context.configure(.{ .address_space_overrides = overrides });
        self.scheduler = .init(testing.allocator);
    }

    fn stop(self: *Agent) void {
        self.scheduler.deinit();
        self.context.deinit();
        network.globalCleanup();
    }

    const Answer = struct {
        came: bool = false,
        status: NetworkError!u16 = 0,

        fn take(context: ?*anyopaque, result: NetworkError!NetworkResponse) void {
            const self: *Answer = @ptrCast(@alignCast(context.?));
            self.came = true;
            var response = result catch |err| {
                self.status = err;
                return;
            };
            defer response.deinit();
            self.status = response.status;
        }
    };

    /// The status of a GET of `url` by who may reach `reach`.
    fn get(self: *Agent, url: []const u8, reach: address_space.Reach) !NetworkError!u16 {
        var answer: Answer = .{};
        _ = try self.scheduler.start(testing.allocator, &.{ .url = url, .method = "GET", .headers = &.{}, .body = null, .reach = reach }, &.{ .network = &self.context, .cert_options = self.context.certOptions() }, Answer.take, &answer);
        const waiting: give_up.Deadline = .default();
        while (!answer.came) {
            if (!waiting.on(url)) return error.NoAnswer;
            _ = self.scheduler.pump();
            clock.sleep(std.time.ns_per_ms);
        }
        return answer.status;
    }
};

/// Two servers of this machine at one port, at the two addresses of the name `localhost`. Null: it has no `::1`.
fn bothFamilies() !?[2]*KeepAliveServer {
    const v4 = try KeepAliveServer.start(testing.allocator, 1);
    errdefer v4.stop();
    const v6 = KeepAliveServer.startOn(testing.allocator, 1, .{ .address = .{ .ip6 = .loopback(v4.listener.port()) } }) catch |err| switch (err) {
        error.AddressUnavailable, error.AddressFamilyUnsupported => {
            v4.stop();
            return null;
        },
        else => return err,
    };
    return .{ v4, v6 };
}

/// How many connections `server` has had since the last time.
fn connections(server: *KeepAliveServer) u32 {
    return server.accepted.swap(0, .acq_rel);
}

test "of a name with an address that a request may reach and one that it may not, the one it may is asked, and the other sees no connection" {
    const v4, const v6 = try bothFamilies() orelse return error.SkipZigTest;
    defer v4.stop();
    defer v6.stop();
    const port = v4.listener.port();
    var url_buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://localhost:{d}/", .{port});
    // An operator says which of the two is the public web's.
    for ([_]struct { public: []const u8, v4: u32, v6: u32 }{ .{ .public = "127.0.0.1", .v4 = 1, .v6 = 0 }, .{ .public = "[::1]", .v4 = 0, .v6 = 1 } }) |case| {
        errdefer std.debug.print("{s} is public\n", .{case.public});
        var word: [64]u8 = undefined;
        const overrides = try std.fmt.bufPrint(&word, "{s}:{d}=public", .{ case.public, port });
        var agent: Agent = undefined;
        try agent.start(overrides);
        defer agent.stop();
        try testing.expectEqual(@as(NetworkError!u16, 200), try agent.get(url, .public_alone));
        try testing.expectEqual(case.v4, connections(v4));
        try testing.expectEqual(case.v6, connections(v6));
        // Again, on the connection that there is.
        try testing.expectEqual(@as(NetworkError!u16, 200), try agent.get(url, .public_alone));
        try testing.expectEqual(@as(u32, 0), connections(v4) + connections(v6));
    }
}

test "where every address of a name is out of reach the request fails as one held back, whoever listens there" {
    const v4, const v6 = try bothFamilies() orelse return error.SkipZigTest;
    defer v4.stop();
    defer v6.stop();
    var agent: Agent = undefined;
    try agent.start("");
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "http://localhost:{d}/", .{v4.listener.port()});
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.LocalNetworkAccess), try agent.get(url, .public_alone));
    // The page said that it goes to the network around this machine, and it does not.
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.LocalNetworkAccess), try agent.get(url, .{ .named = .local }));
    try testing.expectEqual(@as(u32, 0), connections(v4) + connections(v6));
    try testing.expectEqual(@as(NetworkError!u16, 200), try agent.get(url, .{ .named = .loopback }));
    try testing.expectEqual(@as(u32, 1), connections(v4) + connections(v6));
    // The connection that is there now is no way around it.
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.LocalNetworkAccess), try agent.get(url, .public_alone));
    try testing.expectEqual(@as(u32, 0), connections(v4) + connections(v6));
}

test "an address with nobody at it is out of reach as one with somebody is" {
    const refusing = try RefusingPort.hold();
    defer refusing.release();
    var agent: Agent = undefined;
    try agent.start("");
    defer agent.stop();
    for ([_][]const u8{ "127.0.0.1", "0.0.0.0", "[::1]", "[::ffff:127.0.0.1]" }) |host| {
        errdefer std.debug.print("{s}\n", .{host});
        var buffer: [64]u8 = undefined;
        const url = try std.fmt.bufPrint(&buffer, "http://{s}:{d}/", .{ host, refusing.port() });
        try testing.expectEqual(@as(NetworkError!u16, NetworkError.LocalNetworkAccess), try agent.get(url, .public_alone));
    }
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{refusing.port()});
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.ConnectionRefused), try agent.get(url, .all));
}

test "a public address that nobody listens at is told as that" {
    const refusing = try RefusingPort.hold();
    defer refusing.release();
    var word: [64]u8 = undefined;
    var agent: Agent = undefined;
    try agent.start(try std.fmt.bufPrint(&word, "127.0.0.1:{d}=public", .{refusing.port()}));
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{refusing.port()});
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.ConnectionRefused), try agent.get(url, .public_alone));
}

test "a name whose public address answers nobody, and whose other one is out of reach, is held back from that one" {
    const refusing = try RefusingPort.hold();
    defer refusing.release();
    const server = KeepAliveServer.startOn(testing.allocator, 1, .{ .address = .{ .ip6 = .loopback(refusing.port()) } }) catch |err| switch (err) {
        error.AddressUnavailable, error.AddressFamilyUnsupported => return error.SkipZigTest,
        else => return err,
    };
    defer server.stop();
    var word: [64]u8 = undefined;
    var agent: Agent = undefined;
    try agent.start(try std.fmt.bufPrint(&word, "127.0.0.1:{d}=public", .{refusing.port()}));
    defer agent.stop();
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&buffer, "http://localhost:{d}/", .{refusing.port()});
    try testing.expectEqual(@as(NetworkError!u16, NetworkError.LocalNetworkAccess), try agent.get(url, .public_alone));
    try testing.expectEqual(@as(u32, 0), connections(server));
    try testing.expectEqual(@as(NetworkError!u16, 200), try agent.get(url, .all));
}

/// curl's `struct curl_sockaddr` with room for an address of either family.
fn Asked(comptime Address: type) type {
    return extern struct { family: c_int, socktype: c_int = std.c.SOCK.STREAM, protocol: c_int = 0, addrlen: c_uint = @sizeOf(Address), addr: Address };
}

fn expectSpace(expected: address_space.AddressSpace, text: []const u8, port: u16, asked: *const kit.options.SocketAddress) !void {
    var buffer: [40]u8 = undefined;
    const said = asked.say(&buffer).?;
    try testing.expectEqualStrings(text, said.address);
    try testing.expectEqual(port, said.port);
    try testing.expectEqual(expected, address_space.of(said.address, said.port, &.{}));
}

test "the address that a socket is asked for is sorted into its space as one of a connection is" {
    const in = std.c.sockaddr.in;
    const in6 = std.c.sockaddr.in6;
    for ([_]struct { [4]u8, []const u8, address_space.AddressSpace }{
        .{ .{ 0, 0, 0, 0 }, "0.0.0.0", .loopback },
        .{ .{ 127, 0, 0, 1 }, "127.0.0.1", .loopback },
        .{ .{ 192, 168, 18, 7 }, "192.168.18.7", .local },
        .{ .{ 169, 254, 1, 2 }, "169.254.1.2", .local },
        .{ .{ 255, 200, 100, 111 }, "255.200.100.111", .public },
    }) |row| {
        const asked: Asked(in) = .{ .family = std.c.AF.INET, .addr = .{ .port = std.mem.nativeToBig(u16, 8080), .addr = @bitCast(row[0]) } };
        try expectSpace(row[2], row[1], 8080, @ptrCast(&asked));
    }
    for ([_]struct { [16]u8, []const u8, address_space.AddressSpace }{
        .{ @as([15]u8, @splat(0)) ++ .{1}, "0:0:0:0:0:0:0:1", .loopback },
        .{ @splat(0), "0:0:0:0:0:0:0:0", .loopback },
        .{ @as([10]u8, @splat(0)) ++ .{ 0xff, 0xff, 127, 0, 0, 1 }, "0:0:0:0:0:ffff:7f00:1", .loopback },
        .{ @as([10]u8, @splat(0)) ++ .{ 0xff, 0xff, 10, 0, 0, 1 }, "0:0:0:0:0:ffff:a00:1", .local },
        .{ @as([10]u8, @splat(0)) ++ .{ 0xff, 0xff, 8, 8, 8, 8 }, "0:0:0:0:0:ffff:808:808", .public },
        .{ .{ 0xfe, 0x80 } ++ @as([14]u8, @splat(0xab)), "fe80:abab:abab:abab:abab:abab:abab:abab", .local },
        .{ .{ 0x26, 0x06, 0x47, 0 } ++ @as([11]u8, @splat(0)) ++ .{9}, "2606:4700:0:0:0:0:0:9", .public },
    }) |row| {
        const asked: Asked(in6) = .{ .family = std.c.AF.INET6, .addr = .{ .port = std.mem.nativeToBig(u16, 443), .flowinfo = 0, .addr = row[0], .scope_id = 0 } };
        try expectSpace(row[2], row[1], 443, @ptrCast(&asked));
    }
    // A socket of the file system is at no address.
    var buffer: [40]u8 = undefined;
    const asked: Asked(in) = .{ .family = std.c.AF.UNIX, .addr = .{ .port = 0, .addr = 0 } };
    try testing.expect(@as(*const kit.options.SocketAddress, @ptrCast(&asked)).say(&buffer) == null);
}
