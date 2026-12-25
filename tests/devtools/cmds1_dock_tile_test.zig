//! Browser.setDockTile, with which Playwright's Inspector and code generator put their icon into the Mac's Dock before anything else:
//! refused, it stopped them both (200 of Playwright's own tests; GitHub #1001).

const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

test "a client that sets a tile where nothing shows one is told that it is done, as Chrome 160 tells it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{});
    defer fx.stop();
    const client: Tab = .browser(&fx);
    _ = try client.ok("Browser.setDockTile", .{ .image = "iVBORw0KGgo=" });
    _ = try client.ok("Browser.setDockTile", .{ .badgeLabel = "1" });
    _ = try client.ok("Browser.setDockTile", .{});
}
