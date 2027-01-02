//! A tab that was told to close is gone when its page's process goes first (GitHub #2608), and nobody waits for it: neither its clients nor the end of its browser context.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

test "a tab that was told to close is gone when its page's process goes before it has closed, and so is its browser context" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    // (A page may take longer for its end than this test waits for anything.)
    var fx: events.Fixture = .{ .own_processes = true, .close_wait_ms = 10 * give_up.default_ms, .renderer_limit = 8 };
    try fx.start(.{}, &.{ .{ "/page", "<!doctype html><title>page</title>", "" }, .{ "/leaves", "", "" } });
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    for ([_][]const u8{ "Target.closeTarget", "Page.close", "Target.disposeBrowserContext" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const page = try Tab.first(&fx).opened("/page", context);
        try page.run("onpagehide = () => { navigator.sendBeacon('/leaves'); for (;;) (() => 0)(); }");
        const process = try fx.processOf(page.target);
        const from = fx.rec.log.items.len;
        const ends_context = std.mem.eql(u8, method, "Target.disposeBrowserContext");
        const asked = if (ends_context)
            try browser.tell(method, .{ .browserContextId = context })
        else if (std.mem.eql(u8, method, "Page.close"))
            try page.tell(method, .{})
        else
            try browser.tell(method, .{ .targetId = page.target });
        // Its page is at its end, which it does not come to.
        if (!fx.site.awaitAsked("/leaves")) return error.NeverLeft;
        testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        platform.killPageProcess(process);
        _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        _ = try (if (std.mem.eql(u8, method, "Page.close")) page else browser).answerAt(asked);
        // It is no crash to anybody: it was to go.
        try testing.expectEqual(0, fx.rec.countEvents("Inspector.targetCrashed", page.session, from, &.{}));
        try testing.expectEqual(0, fx.rec.countEvents("Target.targetCrashed", "", from, &.{}));
        if (!ends_context) _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    }
}
