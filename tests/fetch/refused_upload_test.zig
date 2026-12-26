//! An upload that the server refuses (GitHub #1590). A server that ends a
//! stream with REFUSED_STREAM has not looked at the request, and one that
//! ends it with HTTP_1_1_REQUIRED wants it over HTTP/1.1 (RFC 9113 7, 8.7):
//! either way the client sends it again, and the page does not notice. Chrome
//! does so (net/http/http_network_transaction.cc
//! GetRetryReasonForIOError, HandleHttp11Required), Firefox does
//! (netwerk/protocol/http/Http2Session.cpp, the session's step for a stream
//! that was reset), and so does libcurl, which carries Crane's requests.
//!
//! What must hold wherever in the body the refusal comes, for one upload and
//! for twenty at once, and for a page that goes away in the middle: each
//! upload arrives whole, with two requests for it; the other requests on the
//! connection go on; and the connection keeps nothing of an upload that has
//! ended (curl_memory.zig counts it).

const std = @import("std");
const testing = std.testing;
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;

const reasons = [_]server_file.Reason{ .refused_stream, .http_1_1_required };
const moments = [_]server_file.When{ .before_the_body, .in_the_body, .after_the_body };

/// Longer than any window that the server gives a stream to begin with.
const body_len = 256 * 1024;
const most = 20;

/// Bytes that say where they stand, and in whose body.
fn makeBody(number: usize) ![]u8 {
    const body = try testing.allocator.alloc(u8, body_len);
    for (body, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast((number + i / 251 + i * (2 * number + 1)) % 26));
    return body;
}

/// Uploads of one page, all at once.
const Uploads = struct {
    count: usize,
    paths: [most][32]u8 = undefined,
    path_lens: [most]usize = undefined,
    bodies: [most][]u8 = undefined,
    jobs: [most]*setup_file.Page.Job = undefined,
    outcomes: [most]Outcome = @splat(.{}),

    fn start(self: *Uploads, setup: *Setup) !void {
        for (0..self.count) |i| {
            self.path_lens[i] = (try std.fmt.bufPrint(&self.paths[i], "{s}/{d}", .{ server_file.upload_prefix, i })).len;
            self.bodies[i] = try makeBody(i);
            errdefer testing.allocator.free(self.bodies[i]);
            self.jobs[i] = try setup.upload(&setup.page, self.path(i), self.bodies[i], &self.outcomes[i]);
        }
    }

    fn deinit(self: *Uploads) void {
        for (self.bodies[0..self.count]) |body| testing.allocator.free(body);
    }

    fn path(self: *const Uploads, i: usize) []const u8 {
        return self.paths[i][0..self.path_lens[i]];
    }

    fn allArrived(self: *const Uploads) bool {
        return Outcome.allArrived(self.outcomes[0..self.count]);
    }
};

/// The connection that the uploads go out on: another page's request waits
/// for its answer there, and the server's settings are known.
fn openConnection(setup: *Setup, held: *Outcome) !void {
    var first: Outcome = .{};
    _ = try setup.get(&setup.other, "/first", &first);
    try setup.until("the first answer", &first, Outcome.arrived);
    try first.expectOk();
    _ = try setup.get(&setup.other, server_file.held_prefix, held);
    try setup.until("the held request", setup, heldAsked);
}

fn heldAsked(setup: *Setup) bool {
    return setup.server.asked(server_file.held_prefix) == 1;
}

/// The other page's request, on the connection that refused, is answered.
fn expectOthersGoOn(setup: *Setup, held: *Outcome) !void {
    setup.server.release();
    try setup.until("the held answer", held, Outcome.arrived);
    try held.expectOk();
}

/// `count` uploads refused together at `when`, and taken when they are sent
/// again. How many small blocks of memory curl has once they have ended,
/// with the connection that refused them still open.
fn refuseAndTake(reason: server_file.Reason, when: server_file.When, count: usize) !usize {
    var setup: Setup = undefined;
    try setup.init(.{ .reason = reason, .when = when, .gather = @intCast(count) });
    errdefer setup.deinit();
    var held: Outcome = .{};
    try openConnection(&setup, &held);
    var uploads: Uploads = .{ .count = count };
    try uploads.start(&setup);
    defer uploads.deinit();
    try setup.until("the uploads' answers", &uploads, Uploads.allArrived);
    for (0..count) |i| {
        try uploads.outcomes[i].expectOk();
        try setup.expectTaken(uploads.path(i), uploads.bodies[i]);
        // Refused once, taken once.
        try testing.expectEqual(@as(u32, 2), setup.server.asked(uploads.path(i)));
    }
    try testing.expectEqual(@as(u32, @intCast(count)), setup.server.refusals.load(.acquire));
    try testing.expectEqual(@as(u32, @intCast(count)), setup.server.taken.load(.acquire));
    try setup.until("the uploads' records to go", &setup, uploadsGone);
    const blocks = setup.memory.liveSmallBlocks();
    try expectOthersGoOn(&setup, &held);
    // The other page's two, and each upload twice.
    try testing.expectEqual(2 + 2 * count, setup.server.requests());
    try setup.finish();
    return blocks;
}

/// Of the records of transfers, those of the held request, of the multi
/// handle and of the connections' share are left.
fn uploadsGone(setup: *Setup) bool {
    return setup.memory.liveTransfers() <= 3;
}

test "an upload that the server refuses is sent again, whole" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (reasons) |reason| for (moments) |when| {
        _ = refuseAndTake(reason, when, 1) catch |err| {
            std.debug.print("{s}, {s}\n", .{ @tagName(reason), @tagName(when) });
            return err;
        };
    };
}

test "twenty uploads that the server refuses at once are sent again, each whole and once" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (reasons) |reason| for (moments) |when| {
        _ = refuseAndTake(reason, when, most) catch |err| {
            std.debug.print("{s}, {s}\n", .{ @tagName(reason), @tagName(when) });
            return err;
        };
    };
}

test "a connection keeps nothing for each of the uploads that it refused" {
    if (!setup_file.runs) return error.SkipZigTest;
    const one = try refuseAndTake(.refused_stream, .before_the_body, 1);
    const twenty = try refuseAndTake(.refused_stream, .before_the_body, most);
    // Something kept for each upload is a block at least for each of the
    // nineteen more. The two counts need not be equal: the connection lives
    // on as its blocks are counted (115 and 114 were seen).
    if (twenty >= one + (most - 1)) {
        std.debug.print("curl's small blocks with the connection open: {d} after one refused upload, {d} after {d}\n", .{ one, twenty, most });
        return error.ConnectionKeepsUploads;
    }
}

test "an upload that is refused as its connection's first request is sent again, whole" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (reasons) |reason| for (moments) |when| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when });
        errdefer setup.deinit();
        var uploads: Uploads = .{ .count = 1 };
        try uploads.start(&setup);
        defer uploads.deinit();
        try setup.until("the upload's answer", &uploads, Uploads.allArrived);
        try uploads.outcomes[0].expectOk();
        try setup.expectTaken(uploads.path(0), uploads.bodies[0]);
        try testing.expectEqual(@as(u32, 2), setup.server.asked(uploads.path(0)));
        try testing.expectEqual(@as(u32, 1), setup.server.refusals.load(.acquire));
        // Whatever connection the next request takes, it is answered.
        var next: Outcome = .{};
        _ = try setup.get(&setup.page, "/next", &next);
        try setup.until("the next answer", &next, Outcome.arrived);
        try next.expectOk();
        try testing.expectEqual(@as(usize, 2 + 1), setup.server.requests());
        try setup.finish();
    };
}

test "a page that goes away while its uploads are refused, or sent again, leaves the other page's request alone" {
    if (!setup_file.runs) return error.SkipZigTest;
    const Leaves = struct {
        setup: *Setup,
        uploads: *Uploads,

        /// The server has the uploads, and refuses none of them yet.
        fn asFar(self: @This()) bool {
            for (0..self.uploads.count) |i| if (self.setup.server.asked(self.uploads.path(i)) == 0) return false;
            return true;
        }
        /// It has refused them; what the page's side has read of it is
        /// anybody's guess.
        fn refused(self: @This()) bool {
            return self.setup.server.refusals.load(.acquire) == self.uploads.count;
        }
        /// It has them all a second time, and has not answered.
        fn takenAgain(self: @This()) bool {
            return self.setup.server.taken.load(.acquire) == self.uploads.count;
        }
    };
    for (reasons) |reason| for ([_]server_file.When{ .before_the_body, .in_the_body }) |when| inline for (.{ Leaves.asFar, Leaves.refused, Leaves.takenAgain }) |moment| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when, .gather = most });
        errdefer setup.deinit();
        setup.server.answers_uploads.store(false, .release);
        var held: Outcome = .{};
        try openConnection(&setup, &held);
        var uploads: Uploads = .{ .count = most };
        try uploads.start(&setup);
        defer uploads.deinit();
        try setup.until("the moment to leave", Leaves{ .setup = &setup, .uploads = &uploads }, moment);
        for (uploads.jobs[0..uploads.count]) |job| setup.page.cancel(job);
        try setup.until("the uploads' records to go", &setup, uploadsGone);
        for (uploads.outcomes[0..uploads.count]) |outcome| try testing.expectEqual(@as(usize, 0), outcome.calls);
        try expectOthersGoOn(&setup, &held);
        // Fewer than two for an upload whose page went before the second.
        try testing.expect(setup.server.requests() <= 2 + 2 * most);
        try setup.finish();
    };
}

test "an upload that the server refuses every time ends in an error, and in no more requests than curl's limit" {
    if (!setup_file.runs) return error.SkipZigTest;
    var setup: Setup = undefined;
    try setup.init(.{ .reason = .refused_stream, .when = .before_the_body, .times = 100 });
    errdefer setup.deinit();
    var held: Outcome = .{};
    try openConnection(&setup, &held);
    var uploads: Uploads = .{ .count = 1 };
    try uploads.start(&setup);
    defer uploads.deinit();
    try setup.until("the upload's end", &uploads, Uploads.allArrived);
    try testing.expect(uploads.outcomes[0].err != null);
    // The first and five more (lib/transfer.c CONN_MAX_RETRIES).
    try testing.expectEqual(@as(u32, 6), setup.server.asked(uploads.path(0)));
    try testing.expectEqual(@as(u32, 0), setup.server.taken.load(.acquire));
    try setup.until("the upload's record to go", &setup, uploadsGone);
    try expectOthersGoOn(&setup, &held);
    try testing.expectEqual(@as(usize, 2 + 6), setup.server.requests());
    try setup.finish();
}
