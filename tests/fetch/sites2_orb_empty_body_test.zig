//! A response of another site that has nothing in its body, and the opaque-response-safelist check (whatwg/fetch#1755 at dacc8c933b;
//! GitHub #1386): there is nothing in it that a block could keep from the page, so it is let through, and a DevTools client is told
//! what the server said - "404", not that the browser refused the answer. Trackers and content networks answer so by the dozen. The
//! table is Chrome 160's.
const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const orb = fetch.algorithms.orb;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;

const allocator = testing.allocator;

const Case = struct {
    request: *InternalRequest,
    response: *InternalResponse,

    fn init(status: u16, content_type: ?[]const u8, nosniff: bool) !Case {
        const request = try InternalRequest.init(allocator, "http://b.test/r");
        errdefer request.deinit();
        try request.setOrigin("http://a.test");
        request.mode = .no_cors;
        request.response_tainting = .@"opaque";
        request.destination = .image;
        const response = try InternalResponse.init(allocator);
        errdefer response.deinit();
        response.status = status;
        try response.addUrl("http://b.test/r");
        if (content_type) |t| try response.header_list.append("Content-Type", t);
        if (nosniff) try response.header_list.append("X-Content-Type-Options", "nosniff");
        return .{ .request = request, .response = response };
    }

    fn deinit(self: *Case) void {
        self.response.deinit();
        self.request.deinit();
    }
};

fn expectAnswer(status: u16, content_type: ?[]const u8, nosniff: bool, body: ?[]const u8, allowed: bool) !void {
    var case = try Case.init(status, content_type, nosniff);
    defer case.deinit();
    const got = try orb.checkWhole(allocator, case.request, case.response, body, null);
    if (got == allowed) return;
    std.debug.print("{d} {?s}{s}, body {?s}: let through {}, want {}\n", .{ status, content_type, if (nosniff) ", nosniff" else "", body, got, allowed });
    return error.TestUnexpectedResult;
}

test "a response of another site with nothing in its body is let through, whatever its status and its type say" {
    for ([_]u16{ 200, 400, 403, 404, 424, 500 }) |status| for ([_]?[]const u8{ "", null }) |body| {
        for ([_]?[]const u8{ null, "image/gif", "text/html", "text/plain", "application/json", "application/octet-stream" }) |content_type| {
            try expectAnswer(status, content_type, false, body, true);
        }
        for ([_]?[]const u8{ null, "image/gif", "application/octet-stream" }) |content_type| try expectAnswer(status, content_type, true, body, true);
        // The head alone decides these (step 3.4).
        for ([_][]const u8{ "text/html", "text/plain", "application/json" }) |content_type| try expectAnswer(status, content_type, true, body, false);
    };
}

test "a response of another site with an error status and something in its body is blocked as before" {
    for ([_]u16{ 400, 404, 500 }) |status| for ([_]?[]const u8{ null, "image/gif", "text/html", "text/plain" }) |content_type| {
        try expectAnswer(status, content_type, false, "not found", false);
        // Though it is a space alone.
        try expectAnswer(status, content_type, false, " ", false);
    };
}

test "a body of which nothing has come yet is not a body with nothing in it" {
    var case = try Case.init(404, null, false);
    defer case.deinit();
    try testing.expectEqual(@as(?orb.Next, null), try orb.checkFirstBytesPrefix(allocator, case.request, case.response, ""));
    // It ended.
    try testing.expectEqual(orb.Next.allowed, try orb.checkFirstBytes(allocator, case.request, case.response, ""));
    // It failed.
    try testing.expectEqual(orb.Next.blocked, try orb.checkFirstBytes(allocator, case.request, case.response, null));
}
