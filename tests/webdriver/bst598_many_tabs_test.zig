//! A client gets every tab that there is, however many (GitHub #2102): Get Window Handles (WebDriver 11.4) and browsingContext.getTree (WebDriver BiDi) had 256.
const std = @import("std");
const testing = std.testing;
const h = @import("harness.zig");

fn listsEachTab() !void {
    var harness = try h.Harness.start("<!doctype html><title>first</title>");
    defer harness.deinit();
    for (0..260) |_| _ = try harness.browser.createTab(.{});

    const answer = try harness.send(.get_window_handles, "{}");
    defer answer.deinit();
    const handles = try std.json.parseFromSlice([]const []const u8, testing.allocator, try answer.data(), .{});
    defer handles.deinit();
    try testing.expectEqual(261, handles.value.len);

    const tree = try harness.browser.navigableTree(testing.allocator, null, null);
    defer @TypeOf(harness.browser.*).freeNavigableTree(testing.allocator, tree);
    try testing.expectEqual(261, tree.len);
}

test "bst598 many tabs: a client gets the handles of two hundred and sixty-one tabs, and a tree of as many" {
    try h.onFreshThread(listsEachTab);
}
