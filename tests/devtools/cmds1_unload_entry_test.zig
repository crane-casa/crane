//! What a page writes into its history in its beforeunload is there after a reload, the entry's state and address and an entry that it adds
//! (GitHub #1553): its scroll position or its form, which it keeps as it is asked whether it may go, was lost to a reload by the page, by
//! the user and by a client.
//!
//! By the letter of HTML it is lost (docs/deviations.md says why, and what the browsers do).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/first", "<!doctype html><title>first</title>", "" },
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/framed", "<!doctype html><title>framed</title><iframe src=/page></iframe>", "" },
};

/// What the page does as it is asked, and where it is after it: its query, its state, and how many entries more there are.
const writes = [_]struct { []const u8, []const u8 }{
    .{ "", " null 0" },
    .{ "history.replaceState('kept', '', '?r')", "?r kept 0" },
    .{ "history.pushState('added', '', '?p')", "?p added 1" },
    .{ "history.replaceState('kept', ''); history.pushState('added', '', '?p'); history.replaceState('more', '')", "?p more 1" },
};

const Way = enum { client, page, go };

/// Reload the page, or its frame, and wait for the page that comes.
fn reload(page: Tab, way: Way, window: []const u8) !void {
    const from = page.fx.rec.log.items.len;
    switch (way) {
        .client => _ = try page.ok("Page.reload", .{}),
        .page => try page.run(try page.format("setTimeout(() => {s}.location.reload(), 0)", .{window})),
        .go => try page.run(try page.format("setTimeout(() => {s}.history.go(0), 0)", .{window})),
    }
    const come = try page.hears("Page.frameNavigated", from, &.{});
    _ = try page.hears("Page.frameStoppedLoading", come, &.{});
}

test "a reload has what the page has written into its history in its beforeunload" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/first", null);
        for ([_]struct { []const u8, []const u8, []const Way }{
            .{ "/page", "window", &.{ .client, .page, .go } },
            .{ "/framed", "frames[0]", &.{ .page, .go } },
        }) |place| for (writes) |row| for (place[2]) |way| {
            const path, const window, _ = place;
            errdefer std.debug.print("{s} in {s}, {t}\n", .{ row[0], path, way });
            try page.go("/first");
            try page.go(path);
            const before = try page.says("String(history.length)");
            try page.run(try page.format("{s}.addEventListener('beforeunload', () => {s}.eval({f}))", .{ window, window, std.json.fmt(row[0], .{}) }));
            try reload(page, way, window);
            try page.expect(row[1], try page.format("[{s}.location.search, String({s}.history.state), history.length - {s}].join(' ')", .{ window, window, before }));
        };
    }
}
