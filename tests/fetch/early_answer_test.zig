//! An upload over HTTP/2 whose answer comes before its body is whole
//! (GitHub #1670).
//!
//! A server can send a complete response before the client has sent its whole
//! request (RFC 9113 8.1): one that says at once that it takes an upload, or
//! that it does not. The page gets that answer, as in Chrome, Firefox and
//! Safari, whether the server reads the rest of the body or asks for its end
//! (RST_STREAM with NO_ERROR, after which a client must not discard the
//! response).
//!
//! The server gives the body room for 64 KiB, answers, and only then gives it
//! room for the rest. So the client has read the whole answer before the last
//! piece of the body can leave, whoever is faster.

const std = @import("std");
const testing = std.testing;
const setup_file = @import("refused_upload_setup.zig");
const Setup = setup_file.Setup;
const Outcome = setup_file.Outcome;
const server_file = setup_file.server_file;

/// Many times the first room, and what curl takes in at once: 64 KiB.
const upload_len = 2 * 1024 * 1024;

fn answeredEarly(comptime status: [:0]const u8, reset: bool) !void {
    var setup: Setup = undefined;
    try setup.init(.{ .when = .after_the_body, .times = 0, .early_status = status, .early_reset = reset });
    errdefer setup.deinit();
    const body = try testing.allocator.alloc(u8, upload_len);
    defer testing.allocator.free(body);
    for (body, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast((i / 251 + i) % 26));
    var uploaded: Outcome = .{};
    _ = try setup.upload(&setup.page, server_file.early_prefix, body, &uploaded);
    try setup.until("the upload's answer", &uploaded, Outcome.arrived);
    if (uploaded.err) |err| std.debug.print("the upload failed: {t}\n", .{err});
    try testing.expectEqual(@as(usize, 1), uploaded.calls);
    try testing.expectEqual(@as(u16, comptime std.fmt.parseInt(u16, status, 10) catch unreachable), uploaded.status);
    try testing.expectEqual(@as(usize, 2), uploaded.body_len);
    // The page has asked once, and its next request is answered.
    try testing.expectEqual(@as(u32, 1), setup.server.asked(server_file.early_prefix));
    var next: Outcome = .{};
    _ = try setup.get(&setup.page, "/next", &next);
    try setup.until("the next answer", &next, Outcome.arrived);
    try next.expectOk();
    try setup.finish();
}

test "an upload that is answered with 200 before its end has its answer" {
    if (!setup_file.runs) return error.SkipZigTest;
    try answeredEarly("200", false);
}

test "an upload that is answered with 413 before its end has its answer" {
    if (!setup_file.runs) return error.SkipZigTest;
    try answeredEarly("413", false);
}

test "an upload whose stream the server ends after its answer has its answer" {
    if (!setup_file.runs) return error.SkipZigTest;
    try answeredEarly("200", true);
    try answeredEarly("413", true);
}
