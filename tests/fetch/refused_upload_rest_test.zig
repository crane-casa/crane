//! What is left of an upload that the server refuses (GitHub #1590): nothing
//! of it goes out as a request that no page made, and nothing of the
//! transfer stays with the connection once it has ended.
//!
//! curl told the connection's HTTP/2 filter that the transfer was over
//! before it sent off what was left of the request (lib/multi.c multi_done).
//! The filter had forgotten the transfer then, took the rest of the body for
//! the head of a new request, and opened a stream for it that named a
//! transfer which was about to be freed. A server that answered that stream
//! made curl read the freed record.

const std = @import("std");
const testing = std.testing;
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;

/// A body that says, every 16 bytes, what a request of HTTP/1 looks like.
const line = "GET / H\nHost:a\n\n";
const body_len = 512 * 1024;

fn makeBody() ![]u8 {
    const body = try testing.allocator.alloc(u8, body_len);
    for (body, 0..) |*byte, i| byte.* = line[i % line.len];
    return body;
}

const reasons = [_]server_file.Reason{ .refused_stream, .http_1_1_required };
const moments = [_]server_file.When{ .before_the_body, .in_the_body };

/// One upload that is refused on a connection that carries another page's
/// request too, to its end.
fn refuseOne(setup: *Setup, held: *Outcome) !void {
    const body = try makeBody();
    defer testing.allocator.free(body);
    var first: Outcome = .{};
    _ = try setup.get(&setup.other, "/first", &first);
    try setup.until("the first answer", &first, Outcome.arrived);
    try first.expectOk();
    _ = try setup.get(&setup.other, server_file.held_prefix, held);
    try setup.until("the held request", setup, struct {
        fn asked(s: *Setup) bool {
            return s.server.asked(server_file.held_prefix) == 1;
        }
    }.asked);
    var uploaded: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.upload_prefix, body, &uploaded);
    try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    try uploaded.expectOk();
    try setup.expectTaken(server_file.upload_prefix, body);
    try testing.expectEqual(@as(u32, 1), setup.server.refusals.load(.acquire));
}

test "nothing of a refused upload's body goes out as a request that no page made" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (reasons) |reason| for (moments) |when| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when });
        errdefer setup.deinit();
        var held: Outcome = .{};
        try refuseOne(&setup, &held);
        if (setup.server.firstOther()) |other| std.debug.print("{s} {s}: the server was asked for {s} {s} of host {s} on connection {d}, stream {d}\n", .{ @tagName(reason), @tagName(when), other.method(), other.path(), other.authority(), other.connection, other.stream });
        try testing.expectEqual(@as(u32, 0), setup.server.others.load(.acquire));
        setup.server.release();
        try setup.until("the held answer", &held, Outcome.arrived);
        try held.expectOk();
        try setup.finish();
    };
}

test "a refused upload's record is not read again once the upload has ended" {
    if (!setup_file.runs) return error.SkipZigTest;
    for (reasons) |reason| for (moments) |when| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when });
        errdefer setup.deinit();
        var held: Outcome = .{};
        try refuseOne(&setup, &held);
        // The upload's record goes on the network's thread; what is left is
        // the held request's, and curl's own.
        const Gone = struct {
            setup: *Setup,
            fn gone(self: @This()) bool {
                // The multi handle's, the share's and the held request's.
                return self.setup.memory.liveTransfers() <= 3;
            }
        };
        try setup.until("the upload's record to go", Gone{ .setup = &setup }, Gone.gone);
        // Whatever the server was asked for, it answers now.
        setup.server.answers_others.store(true, .release);
        setup.server.release();
        try setup.until("the held answer", &held, Outcome.arrived);
        try held.expectOk();
        try setup.finish();
    };
}

test "a page hears the answer to its own upload, whatever the server answers before it on the connection that refused" {
    if (!setup_file.runs) return error.SkipZigTest;
    const body = try makeBody();
    defer testing.allocator.free(body);
    for (reasons) |reason| for (moments) |when| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when });
        errdefer setup.deinit();
        // The upload waits for its answer when it is sent again; everything
        // else is answered.
        setup.server.answers_uploads.store(false, .release);
        setup.server.answers_others.store(true, .release);
        var first: Outcome = .{};
        _ = try setup.get(&setup.other, "/first", &first);
        try setup.until("the first answer", &first, Outcome.arrived);
        var held: Outcome = .{};
        _ = try setup.get(&setup.other, server_file.held_prefix, &held);
        var uploaded: Outcome = .{};
        _ = try setup.upload(&setup.page, server_file.upload_prefix, body, &uploaded);
        try setup.until("the upload's second arrival", &setup, struct {
            fn again(s: *Setup) bool {
                return s.server.taken.load(.acquire) == 1;
            }
        }.again);
        // Behind anything that the server had to say on that connection.
        setup.server.release();
        try setup.until("the held answer", &held, Outcome.arrived);
        const early = uploaded.arrived();
        setup.server.answers_uploads.store(true, .release);
        try setup.until("the upload's answer", &uploaded, Outcome.arrived);
        if (early or first.status != 200 or held.status != 200 or uploaded.status != 200) {
            std.debug.print("{s} {s}: the first request heard {d}, the other page's held one {d}, the upload {d}{s}; the server was asked for {d} that no test made\n", .{
                @tagName(reason),
                @tagName(when),
                first.status,
                held.status,
                uploaded.status,
                if (early) " before the server answered it" else "",
                setup.server.others.load(.acquire),
            });
            return error.HeardAnothersAnswer;
        }
        try setup.finish();
    };
}

test "a page that goes away while its refused uploads are sent again leaves nothing to answer behind" {
    if (!setup_file.runs) return error.SkipZigTest;
    const body = try makeBody();
    defer testing.allocator.free(body);
    const count = 20;
    for (reasons) |reason| for (moments) |when| {
        var setup: Setup = undefined;
        try setup.init(.{ .reason = reason, .when = when, .gather = count });
        errdefer setup.deinit();
        setup.server.answers_uploads.store(false, .release);
        var first: Outcome = .{};
        _ = try setup.get(&setup.other, "/first", &first);
        try setup.until("the first answer", &first, Outcome.arrived);
        var held: Outcome = .{};
        _ = try setup.get(&setup.other, server_file.held_prefix, &held);
        var jobs: [count]*setup_file.Page.Job = undefined;
        var outcomes: [count]Outcome = @splat(.{});
        for (&jobs, &outcomes, 0..) |*job, *outcome, i| {
            var path_buf: [32]u8 = undefined;
            job.* = try setup.upload(&setup.page, try std.fmt.bufPrint(&path_buf, "{s}/{d}", .{ server_file.upload_prefix, i }), body, outcome);
        }
        try setup.until("the uploads' second arrival", &setup, struct {
            fn again(s: *Setup) bool {
                return s.server.taken.load(.acquire) == count;
            }
        }.again);
        for (jobs) |job| setup.page.cancel(job);
        try setup.until("the uploads' records to go", &setup, struct {
            fn gone(s: *Setup) bool {
                return s.memory.liveTransfers() <= 3;
            }
        }.gone);
        setup.server.answers_others.store(true, .release);
        setup.server.release();
        try setup.until("the held answer", &held, Outcome.arrived);
        try held.expectOk();
        try testing.expectEqual(@as(u32, 0), setup.server.others.load(.acquire));
        try setup.finish();
    };
}
