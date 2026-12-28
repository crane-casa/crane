//! What a client hears of a navigation that the page itself asks for: Page.frameScheduledNavigation, with a refresh's time, and
//! Page.frameClearedScheduledNavigation once the page has gone, or stays (GitHub #49). What Chrome 160 says in 36 cases is in
//! wpt-results/lanes/cmds1/evidence/issues49/scheduled-chrome160.txt. (Firefox and Safari do not speak this protocol.)

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/refresh", "<!doctype html><title>refresh</title><meta http-equiv=refresh content='1;url=/next'>", "" },
    .{ "/header", "<!doctype html><title>header</title>", "Refresh: 0;url=/next\r\n" },
    .{ "/late", "<!doctype html><title>late</title><meta http-equiv=refresh content='3600;url=/next'>", "" },
    .{ "/hang", "", "" },
};

/// The events of `of` since `from`, by their names and what they say, in their order.
fn story(tab: Tab, from: usize, frame: []const u8) ![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    const arena = tab.fx.arena_state.allocator();
    for (tab.fx.rec.log.items[from..], from..) |_, i| {
        const event = tab.fx.rec.at(i);
        const method = cdp.stringAt(event, "method") orelse continue;
        for ([_][2][]const u8{ .{ "Page.frameScheduledNavigation", "scheduled" }, .{ "Page.frameRequestedNavigation", "requested" }, .{ "Page.frameStartedNavigating", "started" }, .{ "Page.frameClearedScheduledNavigation", "cleared" }, .{ "Page.navigatedWithinDocument", "within" } }) |name| {
            if (!std.mem.eql(u8, method, name[0]) or !std.mem.eql(u8, cdp.stringAt(event, "params.frameId").?, frame)) continue;
            try out.appendSlice(arena, name[1]);
            if (cdp.stringAt(event, "params.reason")) |reason| try out.print(arena, " {s}", .{reason});
            if (cdp.at(event, "params.delay")) |delay| try out.print(arena, " {f}", .{std.json.fmt(delay, .{})});
            if (std.mem.eql(u8, name[1], "scheduled")) {
                const url = cdp.stringAt(event, "params.url").?;
                try out.print(arena, " {s}", .{if (std.mem.startsWith(u8, url, tab.fx.origin)) url[tab.fx.origin.len..] else url});
            }
            try out.appendSlice(arena, "\n");
        }
    }
    return out.items;
}

/// The tab is at `path`, at or after `from`.
fn there(tab: Tab, from: usize, path: []const u8) !usize {
    return tab.hears("Page.frameNavigated", from, &.{.{ .path = "params.frame.url", .equals = try tab.format("{s}{s}", .{ tab.fx.origin, path }) }});
}

test "a client hears when a page has scheduled a navigation of its own, and when that is over" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Page.enable", .{});
    for ([_]struct { on: []const u8 = "/page", does: []const u8 = "", ends: []const u8 = "/next", says: []const u8 }{
        .{ .does = "location.href = '/next'", .says = "scheduled scriptInitiated 0 /next\nrequested scriptInitiated\nstarted\ncleared\n" },
        .{ .does = "document.body.innerHTML = '<a href=/next>x</a>'; document.querySelector('a').click()", .says = "scheduled anchorClick 0 /next\nrequested anchorClick\nstarted\ncleared\n" },
        .{ .does = "document.body.innerHTML = '<form action=/next method=post></form>'; document.querySelector('form').submit()", .says = "requested formSubmissionPost\nscheduled formSubmissionPost 0 /next\nstarted\ncleared\n" },
        .{ .does = "location.reload()", .ends = "/page", .says = "scheduled reload 0 /page\nrequested reload\nstarted\ncleared\n" },
        // Not its own way there, and none that Chrome tells of: another window's name for this one.
        .{ .does = "open('/next', '_self')", .says = "requested other\nstarted\n" },
        .{ .on = "/refresh", .says = "scheduled metaTagRefresh 1 /next\nrequested metaTagRefresh\nstarted\ncleared\n" },
        .{ .on = "/header", .says = "scheduled httpHeaderRefresh 0 /next\nrequested httpHeaderRefresh\nstarted\ncleared\n" },
    }) |one| {
        errdefer std.debug.print("{s}: {s}\n", .{ one.on, one.does });
        const from = fx.rec.log.items.len;
        const goes = try tab.ok("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ fx.origin, one.on }) });
        const frame = cdp.stringAt(goes, "frameId").?;
        var next = from;
        if (one.does.len != 0) {
            // (The page before this one may have its load event only now.)
            next = try tab.hears("Page.loadEventFired", try there(tab, from, one.on), &.{});
            try tab.run(try tab.format("setTimeout(() => {{ {s} }})", .{one.does}));
        }
        _ = try there(tab, next, one.ends);
        // (The first is the client's own way to the page.)
        const said = try story(tab, from, frame);
        try testing.expect(std.mem.startsWith(u8, said, "started\n"));
        try testing.expectEqualStrings(one.says, said["started\n".len..]);
    }
}

test "a navigation that a page has scheduled is over where the page stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    fx.site.hold("/hang");
    defer fx.site.letGo();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Page.enable", .{});
    for ([_]struct { on: []const u8 = "/page", does: []const u8, says: []const u8 }{
        .{ .does = "location.hash = 'x'", .says = "scheduled scriptInitiated 0 /page#x\nwithin\ncleared\n" },
        .{ .does = "location.href = 'javascript:1'", .says = "scheduled scriptInitiated 0 javascript:1\ncleared\n" },
        .{ .does = "location.href = '/hang'; setTimeout(stop, 0)", .says = "scheduled scriptInitiated 0 /hang\nrequested scriptInitiated\nstarted\ncleared\n" },
        // Nobody waits for the hour: the page gives its refresh up.
        .{ .on = "/late", .does = "stop()", .says = "scheduled metaTagRefresh 3600 /next\ncleared\n" },
    }) |one| {
        errdefer std.debug.print("{s}: {s}\n", .{ one.on, one.does });
        const from = fx.rec.log.items.len;
        const goes = try tab.ok("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ fx.origin, one.on }) });
        _ = try tab.hears("Page.loadEventFired", try there(tab, from, one.on), &.{});
        if (std.mem.eql(u8, one.on, "/late")) _ = try tab.hears("Page.frameScheduledNavigation", from, &.{});
        try tab.run(try tab.format("setTimeout(() => {{ {s} }})", .{one.does}));
        _ = try tab.hears("Page.frameClearedScheduledNavigation", from, &.{});
        const said = try story(tab, from, cdp.stringAt(goes, "frameId").?);
        try testing.expect(std.mem.startsWith(u8, said, "started\n"));
        try testing.expectEqualStrings(one.says, said["started\n".len..]);
    }
}
