//! What a page keeps in the steps of its tab's history has no limit in the specification (GitHub #691): the page goes on with all of it. The browser's process
//! holds the states of the steps nearest to the one shown (held_tab.zig, `most_kept`), and gives them to the tab's next page if this one ends.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

/// Where the page is, and how long the state is that it has there.
const at = "`${history.length}, ${navigation.currentEntry.index}: ${location.search} ${history.state?.length ?? 'none'}`";

test "a page that keeps more in its history than the browser holds goes on with all of it, and the next one has that of the nearest steps" {
    for (events.forms) |own| {
        errdefer std.debug.print("\na process for each page: {}\n", .{own});
        var fx: events.Fixture = .{ .own_processes = own };
        try fx.start(.{}, &pages);
        defer fx.stop();
        _ = try fx.call("Page.enable", "{}");
        try fx.navigate("/page");
        // 270 MB together: more than a message between two processes has room for, and than the browser takes of a page.
        for (0..9) |i| try fx.run(try std.fmt.allocPrint(fx.arena_state.allocator(), "history.pushState('{d}'.repeat(3e7), '', '?{d}')", .{ i, i }));
        try testing.expectEqualStrings("10, 9: ?8 30000000", try fx.evaluate(at));
        try fx.run("history.go(-8)");
        try testing.expectEqualStrings("10, 1: ?0 30000000", try fx.evaluate(at));
        try fx.run("history.go(8)");
        try testing.expectEqualStrings("10, 9: ?8 30000000", try fx.evaluate(at));
        // (Page.crash ends a page's process: GitHub #1308.)
        if (!own) continue;

        const before = fx.rec.log.items.len;
        _ = try fx.rec.send("Page.crash", "{}", fx.session);
        _ = try fx.rec.awaitEvent("Inspector.targetCrashed", fx.session, before, &.{});
        _ = try fx.call("Page.reload", "{}");
        try fx.settle();
        // The page that is loaded again starts without a state (joint_history.RestoreCurrent.afresh); that of the step behind it was held, and of the first none was.
        try testing.expectEqualStrings("10, 9: ?8 none", try fx.evaluate(at));
        try fx.run("history.back()");
        try testing.expectEqualStrings("10, 8: ?7 30000000", try fx.evaluate(at));
        try fx.run("history.go(-7)");
        try testing.expectEqualStrings("10, 1: ?0 none", try fx.evaluate(at));
        try fx.run("history.pushState('new', '', '?new')");
        try testing.expectEqualStrings("3, 2: ?new 3", try fx.evaluate(at));
    }
}
