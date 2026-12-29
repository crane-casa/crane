//! A fetch that crosses to another process (src/service_worker/away_fetch.zig, GitHub #691): its bodies, piece by piece, its request and its response.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const away_fetch = @import("service_worker").away_fetch;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const BodyRelay = fetch.internal.service_worker_fetch.BodyRelay;
const Outgoing = away_fetch.Outgoing;
const Incoming = away_fetch.Incoming;
const WireRequest = away_fetch.WireRequest;
const WireResponse = away_fetch.WireResponse;
const window = away_fetch.window;
const piece = away_fetch.piece;

/// Keeps what an `Outgoing` says, and reads it when it is let.
const Heard = struct {
    text: std.ArrayListUnmanaged(u8) = .empty,
    pieces: usize = 0,
    end: BodyRelay.End = .open,
    overs: usize = 0,

    fn sayer(self: *Heard) Outgoing.Sayer {
        return .{ .context = self, .number = 7, .say = say, .over = over };
    }

    fn say(context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        testing.expectEqual(7, number) catch @panic("another number");
        self.text.appendSlice(testing.allocator, bytes) catch @panic("no memory");
        self.pieces += 1;
        self.end = end;
    }

    fn over(context: *anyopaque, _: u64) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.overs += 1;
    }
};

test "a body is said in pieces, and no further ahead of its reader than the window" {
    var heard: Heard = .{};
    defer heard.text.deinit(testing.allocator);
    const relay = try BodyRelay.create(testing.allocator);
    const outgoing = try Outgoing.create(testing.allocator, relay, heard.sayer());
    const bytes = try testing.allocator.alloc(u8, window + piece + 5);
    defer testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i / 7);
    // Some is there before it begins.
    try testing.expect(relay.write(bytes[0..3]));
    outgoing.begin();
    try testing.expectEqual(3, heard.text.items.len);
    try testing.expect(relay.write(bytes[3..]));
    relay.close();
    const ahead = heard.text.items.len;
    try testing.expect(ahead >= window and ahead < window + piece);
    try testing.expectEqual(.open, heard.end);
    outgoing.taken(piece);
    try testing.expect(heard.text.items.len > ahead);
    outgoing.taken(window);
    try testing.expectEqual(.closed, heard.end);
    try testing.expectEqual(1, heard.overs);
    try testing.expect(std.mem.eql(u8, bytes, heard.text.items));
    // Late words change nothing.
    outgoing.taken(1);
    outgoing.cancel();
    outgoing.release();
    relay.release();
}

test "a body that nobody reads before it begins says nothing, and is let go of whole" {
    var heard: Heard = .{};
    defer heard.text.deinit(testing.allocator);
    for ([_]bool{ true, false }) |begins| {
        const relay = try BodyRelay.create(testing.allocator);
        try testing.expect(relay.write("ab"));
        const outgoing = try Outgoing.create(testing.allocator, relay, heard.sayer());
        outgoing.cancel();
        if (begins) outgoing.begin();
        try testing.expect(!relay.write("c"));
        outgoing.release();
        relay.release();
    }
    try testing.expectEqual(0, heard.pieces);
}

test "a body that nobody reads any more stops its writer; one that fails says so" {
    var heard: Heard = .{};
    defer heard.text.deinit(testing.allocator);
    for ([_]bool{ true, false }) |cancels| {
        const relay = try BodyRelay.create(testing.allocator);
        const outgoing = try Outgoing.create(testing.allocator, relay, heard.sayer());
        outgoing.begin();
        try testing.expect(relay.write("ab"));
        if (cancels) {
            outgoing.cancel();
            try testing.expect(!relay.write("c"));
        } else {
            relay.fail();
            try testing.expectEqual(.errored, heard.end);
        }
        outgoing.release();
        relay.release();
    }
    try testing.expectEqualStrings("abab", heard.text.items);
}

test "the reader of a body from another process says what it has taken, and when it wants no more" {
    const Hears = struct {
        bytes: u64 = 0,
        cancels: usize = 0,

        fn taken(context: *anyopaque, _: u64, bytes: u64) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.bytes += bytes;
        }

        fn cancelled(context: *anyopaque, _: u64) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.cancels += 1;
        }
    };
    for ([_]bool{ true, false }) |cancels| {
        var hears: Hears = .{};
        const relay = try Incoming.createRelay(testing.allocator, .{ .context = &hears, .number = 1, .taken = Hears.taken, .cancelled = Hears.cancelled });
        try testing.expect(relay.write("abc"));
        if (cancels) {
            relay.cancel();
            try testing.expectEqual(1, hears.cancels);
            try testing.expect(!relay.write("d"));
        } else {
            relay.close();
            const all = try relay.collect(testing.allocator, 10_000, null);
            defer testing.allocator.free(all);
            try testing.expectEqualStrings("abc", all);
            try testing.expectEqual(3, hears.bytes);
        }
        relay.release();
        relay.release();
    }
}

test "a request and a response cross whole" {
    const allocator = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try request.setMethod("POST");
    try request.header_list.append("X-One", "1");
    try request.header_list.append("X-Two", "2");
    try request.setReferrerUrl("https://a.test/");
    try request.setOrigin("https://b.test");
    try request.setIntegrityMetadata("sha256-x");
    request.mode = .cors;
    request.destination = .script;
    request.redirect_tainted = true;
    request.user_activation = true;
    const wired: WireRequest = try .of(arena, request, .{ .whole = "body" });
    const made = try wired.make(allocator);
    defer made.deinit();
    try WireRequest.giveBody(made, wired.body.whole);
    try testing.expectEqualDeep(wired, try WireRequest.of(arena, made, .{ .whole = made.body.?.body.getBytes() }));

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    response.response_type = .cors;
    response.status = 203;
    try response.setStatusMessage("Fine");
    try response.header_list.append("Content-Type", "text/plain");
    try response.addUrl("https://a.test/x");
    try response.addUrl("https://a.test/y");
    try response.cors_exposed_header_name_list.append(allocator, try allocator.dupe(u8, "x"));
    try response.setCacheName("v1");
    response.body_info = .{ .encoded_size = 3, .decoded_size = 9, .content_encoding = "gzip" };
    response.service_worker_timing_info = .{ .start_time = 1.5, .fetch_event_dispatch_time = 2.5 };
    response.address_space = .loopback;
    const head: WireResponse = try .of(arena, response);
    try testing.checkAllAllocationFailures(allocator, struct {
        fn cross(own: std.mem.Allocator, said: *const WireResponse, scratch: std.mem.Allocator) !void {
            const back = try said.make(own);
            defer back.deinit();
            try testing.expectEqualDeep(said.*, try WireResponse.of(scratch, back));
        }
    }.cross, .{ &head, arena });
}
