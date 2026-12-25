//! A page with a frame that has no page of its own is reloaded in a browser that keeps no page (Chrome's --disable-back-forward-cache,
//! which Playwright and Puppeteer start every browser with): its frame takes up the history that the frame before it left (GitHub
//! #1297). Each of these ended the browser.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/empty", "<!doctype html><title>empty</title><iframe></iframe><iframe src=about:blank></iframe>", "" },
    // Playwright's page-history.spec.ts, "regression test for issue 20791".
    .{ "/sent", "<!doctype html><title>sent</title><iframe id=f></iframe><script>setTimeout(() => f.contentDocument.location.href = '/x', 0)</script>", "" },
    .{ "/x", "<!doctype html><title>x</title>", "" },
};

test "a page with an empty frame is reloaded, and again, and shown once more by the user's Back" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .back_forward_cache_size = 0 }, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    for ([_][]const u8{ "/empty", "/sent" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        try tab.go(path);
        const length = try tab.says("history.length");
        for (0..3) |_| {
            const from = fx.rec.log.items.len;
            _ = try tab.ok("Page.reload", .{});
            _ = try fx.rec.awaitEvent("Page.loadEventFired", tab.session, from, &.{});
            try testing.expectEqualStrings(length, try tab.says("history.length"));
            try testing.expectEqualStrings(path, try tab.says("location.pathname"));
        }
        try tab.go("/x");
        const from = fx.rec.log.items.len;
        try tab.run("history.back()");
        _ = try fx.rec.awaitEvent("Page.loadEventFired", tab.session, from, &.{});
        try testing.expectEqualStrings(path, try tab.says("location.pathname"));
    }
}
