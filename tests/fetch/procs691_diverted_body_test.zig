//! The rest of a body that the browser's process takes in the place of the page's (GitHub #2560; src/fetch/network/relay.zig `divert`): every byte is the one's or the
//! other's, and what the page's process does from then on is nothing to it.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const ipc = @import("ipc");
const network = @import("fetch").network;
const rig_file = @import("page_network_rig");
const Rig = rig_file.Rig;
const Heard = rig_file.Heard;
const HoldServer = @import("netthread1_hold_server.zig").HoldServer;
const TestServer = @import("test_server.zig").TestServer;

/// Who has it: what it was given, in its order.
const Rest = struct {
    mutex: std.Io.Mutex = .init,
    body: std.ArrayList(u8) = .empty,
    ended: ?enum { whole, lost } = null,
    is_released: bool = false,
    /// The last piece, which is given back late.
    late: ?network.relay.Lent = null,

    fn taker(self: *Rest) network.relay.Taker {
        return .{ .context = self, .body = more, .ended = end, .release = release };
    }

    fn of(context: *anyopaque) *Rest {
        return @ptrCast(@alignCast(context));
    }

    fn lock(self: *Rest) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Rest) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    fn more(context: *anyopaque, piece: network.relay.Lent) void {
        const self = of(context);
        self.lock();
        const before = self.late;
        self.late = piece;
        self.body.appendSlice(testing.allocator, piece.bytes) catch @panic("no memory");
        self.unlock();
        if (before) |its| its.giveBack();
    }

    fn end(context: *anyopaque, result: network.NetworkError!void) void {
        const self = of(context);
        self.lock();
        defer self.unlock();
        self.ended = if (result) |_| .whole else |_| .lost;
    }

    fn release(context: *anyopaque) void {
        const self = of(context);
        self.lock();
        defer self.unlock();
        self.is_released = true;
    }

    fn count(self: *Rest) usize {
        self.lock();
        defer self.unlock();
        return self.body.items.len;
    }

    fn isOver(self: *Rest) bool {
        self.lock();
        defer self.unlock();
        return self.ended != null;
    }

    /// What it has of the network goes back, and nothing is left there that knows it.
    fn letGo(self: *Rest, diverted: network.relay.Diverted) !void {
        self.lock();
        const late = self.late;
        self.late = null;
        self.unlock();
        if (late) |piece| piece.giveBack();
        diverted.end();
        const waiting: give_up.Deadline = .default();
        while (true) {
            self.lock();
            const is_released = self.is_released;
            self.unlock();
            if (is_released) break;
            try waiting.check("the network to let go of it");
            clock.sleep(std.time.ns_per_ms / 2);
        }
        self.body.deinit(testing.allocator);
    }
};

/// The page's agent takes what arrives, until `reached`.
fn until(scheduler: *network.NetworkScheduler, what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) bool) !void {
    const waiting: give_up.Deadline = .default();
    while (!reached(context)) {
        try waiting.check(what);
        _ = scheduler.pump();
        clock.sleep(std.time.ns_per_ms / 2);
    }
}

fn hasHead(heard: *Heard) bool {
    return heard.status != 0;
}

fn hasBody(heard: *Heard) bool {
    return heard.body.items.len != 0;
}

test "the rest of a body is whose it was given to, from the head on or behind a part of it, whether its page stays or goes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    for ([_]bool{ false, true }) |behind_a_part| for ([_]enum { page_stays, page_cancels, page_goes, nobody_wants_it }{ .page_stays, .page_cancels, .page_goes, .nobody_wants_it }) |way| {
        errdefer std.debug.print("behind a part: {}, {t}\n", .{ behind_a_part, way });
        var server: HoldServer = undefined;
        try server.start();
        defer server.stop();
        var rig: Rig = undefined;
        try rig.init(.{});
        defer rig.deinit();
        var scheduler: network.NetworkScheduler = .init(testing.allocator);
        defer scheduler.deinit();
        var url_buf: [128]u8 = undefined;
        const request: network.NetworkRequest = .{ .url = try server.url(&url_buf, "/parts"), .method = "GET", .headers = &.{}, .body = null };
        var heard: Heard = .{};
        defer heard.deinit();
        const job = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
        const number = job.exchange.id;
        // Of an answer whose head is not there yet nobody has the rest.
        var rest: Rest = .{};
        try testing.expectEqual(null, rig.relay.divert(number, rest.taker()));
        try testing.expect(!rest.is_released);
        server.sendPart();
        try until(&scheduler, "the head", &heard, hasHead);
        if (behind_a_part) {
            server.sendPart();
            try until(&scheduler, "the first part", &heard, hasBody);
        }
        const diverted = rig.relay.divert(number, rest.taker()) orelse return error.NoRest;
        try testing.expectEqual(@as(u64, if (behind_a_part) "first ".len else 0), diverted.at);
        // It is the page's no more, and nobody else's a second time.
        try testing.expectEqual(0, rig.relay.inFlight());
        try testing.expectEqual(null, rig.relay.divert(number, rest.taker()));
        switch (way) {
            .page_stays => {},
            .page_cancels => scheduler.cancel(job),
            .page_goes => rig.endPage(),
            .nobody_wants_it => {
                try rest.letGo(diverted);
                continue;
            },
        }
        if (!behind_a_part) server.sendPart();
        server.sendPart();
        const waiting: give_up.Deadline = .default();
        while (!rest.isOver()) {
            try waiting.check("the end of the body");
            _ = scheduler.pump();
            clock.sleep(std.time.ns_per_ms / 2);
        }
        try testing.expectEqualStrings(if (behind_a_part) "second" else "first second", rest.body.items);
        try testing.expectEqual(.whole, rest.ended.?);
        if (way == .page_stays) try testing.expectEqualStrings("first "[0..@intCast(diverted.at)], heard.body.items);
        try rest.letGo(diverted);
    };
}

fn bytesIn(exchange: *network.scheduler.Exchange) usize {
    std.Io.Threaded.mutexLockUncancelable(&exchange.mutex);
    defer std.Io.Threaded.mutexUnlock(&exchange.mutex);
    return exchange.body_len;
}

test "a long body that is given over in the middle has each of its bytes once, and waits for who has it" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const server = try TestServer.start(testing.allocator);
    defer server.stop();
    const kib = 12 * 1024;
    var base: [128]u8 = undefined;
    var url_buf: [160]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "{s}/big/{d}", .{ server.getBaseUrl(&base), kib });
    // counted wait: a round is one more of the places at which the body is given over; what it waits for has a limit of its own.
    for (0..8) |eighths| {
        var rig: Rig = undefined;
        try rig.init(.{});
        defer rig.deinit();
        var scheduler: network.NetworkScheduler = .init(testing.allocator);
        defer scheduler.deinit();
        const request: network.NetworkRequest = .{ .url = url, .method = "GET", .headers = &.{}, .body = null };
        var heard: Heard = .{};
        defer heard.deinit();
        const job = try scheduler.startStreaming(testing.allocator, &request, &rig.route(), heard.client());
        // So much is with the page, which takes nothing yet: there is no more of it than the bound.
        const waiting: give_up.Deadline = .default();
        while (bytesIn(job.exchange) < eighths * (network.scheduler.max_buffered / 8)) {
            try waiting.check("the beginning");
            clock.sleep(std.time.ns_per_ms / 2);
        }
        var rest: Rest = .{};
        // (Its head may be on its way.)
        const diverted = while (waiting.on("an answer")) {
            if (rig.relay.divert(job.exchange.id, rest.taker())) |diverted| break diverted;
            clock.sleep(std.time.ns_per_ms / 2);
        } else return error.NeverAnswered;
        // The page is given what it was sent by then, and no more.
        const Sent = struct {
            heard: *Heard,
            at: u64,

            fn has(self: @This()) bool {
                return self.heard.body.items.len >= self.at;
            }
        };
        try until(&scheduler, "what the page was sent", Sent{ .heard = &heard, .at = diverted.at }, Sent.has);
        // What is not taken holds the transfer up (one write of curl's past the bound at most).
        var taken: usize = 0;
        while (!rest.isOver()) {
            try waiting.check("the rest");
            const has = rest.count();
            try testing.expect(has - taken < network.scheduler.max_buffered + 1024 * 1024);
            diverted.taken(has - taken);
            taken = has;
            clock.sleep(std.time.ns_per_ms / 2);
        }
        _ = scheduler.pump();
        try testing.expectEqual(diverted.at, heard.body.items.len);
        try testing.expect(!heard.ended);
        try testing.expectEqual(kib * 1024, heard.body.items.len + rest.count());
        for ([_][]const u8{ heard.body.items, rest.body.items }) |bytes| try testing.expect(std.mem.allEqual(u8, bytes, 'x'));
        try rest.letGo(diverted);
    }
}
