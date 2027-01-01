//! A client asks for a tab's history right after the page has added to it (GitHub #2449): it has all of it, and may go to each entry, in one process and with a
//! process for each page. Page.getNavigationHistory waits for nothing of the page (held_commands.goesBesideDialogs), so it came before the task that lists what
//! a pushState() has made; and so did Page.navigateToHistoryEntry, which goes ahead of the page's tasks. Here a dialog holds that task back.
//!
//! Puppeteer's own test of the way back over a pushState() passes in Chrome 160; beside a dialog Chrome was not asked. Firefox and Safari have no DevTools
//! protocol of their own to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/first", "<!doctype html><title>first</title>", "" },
    .{ "/page", "<!doctype html><title>page</title>", "" },
};

/// The page at /page, which it came to from /first, runs `script`, and stands in a dialog behind it.
fn stands(fx: *events.Fixture, script: []const u8) !struct { page: Tab, evaluate: i64 } {
    const page: Tab = .first(fx);
    try page.go("/first");
    try page.go("/page");
    const from = fx.rec.log.items.len;
    const evaluate = try page.tell("Runtime.evaluate", .{ .expression = try page.format("{s}; alert('stands')", .{script}) });
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
    return .{ .page = page, .evaluate = evaluate };
}

test "a client has the entries that the page has just added, and goes to one" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        const at = try stands(&fx, "history.pushState(1, '', '?1'); history.pushState(2, '', '?2')");
        try testing.expectEqualStrings("/first first, /page page, /page?1 page, */page?2 page", try fx.history());
        const listed = try at.page.ok("Page.getNavigationHistory", .{});
        // Its way there ends the dialog, and goes ahead of all that the page has to do.
        _ = try at.page.ok("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(cdp.at(listed, "entries").?.array.items[2], "id").?.integer });
        _ = try at.page.answerAt(at.evaluate);
        try fx.settle();
        try testing.expectEqualStrings("/first first, /page page, */page?1 page, /page?2 page", try fx.history());
        try at.page.expect("?1 1", "`${location.search} ${history.state}`");
    }
}

test "a client has no more entries than a tab keeps, whatever the page has just added" {
    for (events.forms) |own_processes| {
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        const at = try stands(&fx, "for (let i = 0; i < 150; i++) history.pushState(i, '', '?' + i)");
        const beside = try fx.history();
        try testing.expectEqual(100, cdp.at(try at.page.ok("Page.getNavigationHistory", .{}), "entries").?.array.items.len);
        try testing.expect(std.mem.endsWith(u8, beside, ", */page?149 page"));
        _ = try at.page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        _ = try at.page.answerAt(at.evaluate);
        try fx.settle();
        try testing.expectEqualStrings(beside, try fx.history());
    }
}
