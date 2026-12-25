//! A page whose script the debugger has paused, and a client that closes it (GitHub
//! #1265): it closes, as in Chrome for Testing 160.0.8195.19 (wpt-results/lanes/cmds1/
//! evidence/popups/pauseclose-chrome160.txt), and the other pages of its context go on.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

test "a client closes a page that stands at a breakpoint, and the pages beside it go on" {
    for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other: Tab = .first(&fx);
        const client: Tab = .browser(&fx);
        try other.go("/other");
        const page = try other.beside("/page");
        _ = try page.ok("Debugger.enable", .{});
        const from = fx.rec.log.items.len;
        _ = try page.tell("Runtime.evaluate", .{ .expression = "debugger; document.title = 'it went on'" });
        _ = try page.hears("Debugger.paused", from, &.{});
        if (method[0] == 'T') {
            _ = try client.ok(method, .{ .targetId = page.target });
        } else _ = try page.tell(method, .{});
        _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        try other.expect("other, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
    }
}
