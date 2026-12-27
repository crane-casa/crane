//! Numbers of a WebDriver client's at the edges of their kind (GitHub #1860): a duration is "an Integer greater than or equal to 0" (15.4,
//! "process a pause action" step 2), no larger than the maximum safe integer, and the longest implicit wait ends no browser.
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

const page = "<!doctype html><body><p id=plain>plain</p></body>";

fn refuses(harness: *h.Harness, action: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{action});
    const actions = try std.fmt.allocPrint(testing.allocator, "{{\"actions\":[{s}]}}", .{action});
    defer testing.allocator.free(actions);
    const answer = try harness.send(.perform_actions, actions);
    defer answer.deinit();
    try testing.expectEqual(h.ErrorCode.invalid_argument, try answer.errorCode());
}

fn refusesDurations() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    var buffer: [256]u8 = undefined;
    // WebDriver's own tests ask these (perform_actions/invalid.py), but for the last three.
    for ([_][]const u8{ "-1", "0.1", "null", "\"foo\"", "true", "[]", "{}", "9007199254740992", "18446744073709551616", "1e308", "1e400" }) |duration| {
        for ([_][]const u8{ "none", "key", "pointer", "wheel" }) |source| {
            try refuses(&harness, try std.fmt.bufPrint(&buffer, "{{\"type\":\"{s}\",\"id\":\"a\",\"actions\":[{{\"type\":\"pause\",\"duration\":{s}}}]}}", .{ source, duration }));
        }
        try refuses(&harness, try std.fmt.bufPrint(&buffer, "{{\"type\":\"pointer\",\"id\":\"a\",\"actions\":[{{\"type\":\"pointerMove\",\"x\":0,\"y\":0,\"duration\":{s}}}]}}", .{duration}));
        try refuses(&harness, try std.fmt.bufPrint(&buffer, "{{\"type\":\"wheel\",\"id\":\"a\",\"actions\":[{{\"type\":\"scroll\",\"x\":0,\"y\":0,\"deltaX\":0,\"deltaY\":0,\"duration\":{s}}}]}}", .{duration}));
    }
    const answer = try harness.eval("return document.getElementById('plain').textContent;");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("\"plain\"", answer);
}

test "a duration of an action is an Integer from 0 to the maximum safe one, or an invalid argument" {
    try h.onFreshThread(refusesDurations);
}

fn waitsLongest() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    try harness.browser.current_context.?.runScript("setTimeout(() => { document.body.innerHTML = '<p id=late>late</p>'; }, 60)");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"using\":\"css selector\",\"value\":\"#late\"}", .{});
    defer parsed.deinit();
    const answer = try harness.call(.{ .command = .find_element, .parameters = parsed.value, .timeouts = .{ .implicit = std.math.maxInt(u64) } });
    defer answer.deinit();
    const id = try h.referenceOf(try answer.data(), h.element_identifier);
    testing.allocator.free(id);
}

test "an implicit wait as long as a client can say it finds the element that comes" {
    try h.onFreshThread(waitsLongest);
}
