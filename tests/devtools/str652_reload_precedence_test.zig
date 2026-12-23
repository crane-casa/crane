//! The user's own reload and address beside what a page asks for (GitHub #942,
//! #955; [rulings str652-61, str652-63]): a reload and a navigation of a page are
//! one like the other, the last one asked for wins (tests/html/
//! str652_reload_order_test.zig), and what the browser's own side asks for stays
//! ahead of what the page does on its own.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;
const markup = events.markup;

const pages = [_]events.Page{
    .{ "/a", markup("a", ""), "" },
    .{ "/b", markup("b", ""), "" },
    .{ "/c", markup("c", ""), "" },
    .{ "/two", markup("two", "<iframe src=/f1></iframe>"), "" },
    .{ "/f1", "<!doctype html><title>f1</title>f1", "" },
    .{ "/f2", "<!doctype html><title>f2</title>f2", "" },
};

fn start(f: *Fixture) !void {
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    errdefer f.stop();
    try f.enable();
    _ = try f.call("Network.enable", "{}");
}

/// The requests since the last call, without the cache's headers.
fn asked(f: *Fixture) ![]const u8 {
    const arena = f.arena_state.allocator();
    const all = try f.site.takeAsked(arena);
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (out.items.len > 0) try out.append(arena, ' ');
        try out.appendSlice(arena, line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len]);
    }
    return out.items;
}

test "an address that the user gives while the page's own reload waits for its turn: the reload is not run" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/two");
    try f.run("frames[0].location.href = '/f2'");
    _ = try asked(&f);
    // The frame's Back waits for its page, and the tab's reload for the Back.
    f.site.hold("/f1");
    _ = try f.evaluate("frames[0].history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    _ = try f.evaluate("location.reload(), ''");
    const arena = f.arena_state.allocator();
    const answer = try f.call("Page.navigate", try std.fmt.allocPrint(arena, "{{\"url\":\"{s}/c\"}}", .{f.origin}));
    try testing.expect(answer.object.get("loaderId") != null);
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/two two, */c c", try f.history());
    try testing.expectEqualStrings("/f1 /c", try asked(&f));
}

test "an address that the user has given is not lost to a reload that the page asks for on its own" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/a");
    _ = try asked(&f);
    f.site.hold("/b");
    const command = try f.rec.send("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/b\"}}", .{f.origin}), f.session);
    try testing.expect(f.site.awaitHeld());
    _ = try f.evaluate("location.reload(), ''");
    _ = try f.evaluate("navigation.reload(), history.go(0), ''");
    f.site.letGo();
    _ = try f.rec.result(command);
    try f.settle();
    try testing.expectEqualStrings("/a a, */b b", try f.history());
    try testing.expectEqualStrings("/b", try asked(&f));
}

test "the user's reload ends the navigation that a page has on its way, and the client hears of one that was cancelled" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/a");
    _ = try asked(&f);
    try f.skip();
    f.site.hold("/b");
    _ = try f.evaluate("location.href = '/b', ''");
    try testing.expect(f.site.awaitHeld());
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("*/a a", try f.history());
    try testing.expectEqualStrings("/b /a", try asked(&f));
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F1 /b
        \\frameStartedNavigating differentDocument F1 L2 /b
        \\frameStartedLoading F1
        \\loadingFailed Document net::ERR_ABORTED canceled
        \\frameStartedNavigating reload F1 L3 /a
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L3 /a
        \\frameStoppedLoading F1
    , .{ .methods = &.{ "frame", "loadingFailed" } });
}
