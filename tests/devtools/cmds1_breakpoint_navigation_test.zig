//! A client takes a page elsewhere that stands at a breakpoint (GitHub #1266): it goes, without a resume, whatever breakpoints its script
//! would come to. Its command waited for a client's Debugger.resume, and so did all that the page was to load.
//!
//! Chrome 160 the same (wpt-results/lanes/cmds1/evidence/hunt/breaknav.py): the page goes at once, and the script that it stood in goes on
//! with the page as it was. A navigation within the page leaves it at the breakpoint. Firefox and Safari have not these commands.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/first", "<!doctype html><title>first</title>", "" },
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

const place = "document.title + location.hash + ' ' + (localStorage.said ?? '')";

/// The page says `where` of itself at last.
fn comesTo(page: Tab, where: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    var said: []const u8 = "";
    while (waiting.on(where)) {
        const answer = try page.ask("Runtime.evaluate", .{ .expression = place });
        said = cdp.stringAt(answer, "result.result.value") orelse "";
        if (std.mem.eql(u8, said, where)) return;
        std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    }
    std.debug.print("it says: {s}\n", .{said});
    return error.NeverThere;
}

/// The page at /page, which it came to from /first, in a timer's script that has stopped at a `debugger` and will come to two more.
fn stand(page: Tab) !void {
    try page.go("/first");
    try page.go("/page");
    for ([_][]const u8{ "Runtime.enable", "Debugger.enable" }) |method| _ = try page.ok(method, .{});
    const from = page.fx.rec.log.items.len;
    try page.run("localStorage.said = '', onpagehide = () => { debugger; localStorage.said += ' hidden'; }, setTimeout(() => { debugger; localStorage.said += ' went on'; debugger; localStorage.said += ' to its end'; })");
    _ = try page.hears("Debugger.paused", from, &.{});
}

/// The history's entry before the one that the page is at.
fn entryBefore(page: Tab) !i64 {
    const history = try page.ok("Page.getNavigationHistory", .{});
    const index: usize = @intCast(cdp.at(history, "currentIndex").?.integer - 1);
    return cdp.at(cdp.at(history, "entries").?.array.items[index], "id").?.integer;
}

test "a page that stands at a breakpoint goes where its client takes it, and its script goes on to its end" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try leaves(pages_in);
    }
}

fn leaves(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    for ([_][2][]const u8{ .{ "Page.navigate", "other" }, .{ "Page.reload", "page" }, .{ "Page.navigateToHistoryEntry", "first" } }) |way| for ([_]Tab{ page, other }) |who| {
        errdefer std.debug.print("{s}, by another session: {}\n", .{ way[0], who.session.ptr != page.session.ptr });
        try stand(page);
        const from = fx.rec.log.items.len;
        const answer = if (std.mem.endsWith(u8, way[0], "e"))
            try who.ask(way[0], .{ .url = try page.format("{s}/other", .{fx.origin}) })
        else if (std.mem.endsWith(u8, way[0], "y"))
            try who.ask(way[0], .{ .entryId = try entryBefore(who) })
        else
            try who.ask(way[0], .{});
        try testing.expect(cdp.at(answer, "result") != null and cdp.at(answer, "result.errorText") == null);
        _ = try page.hears("Page.frameNavigated", from, &.{});
        try comesTo(page, try page.format("{s}  went on to its end hidden", .{way[1]}));
        // The next page's breakpoints are the client's again.
        const next = fx.rec.log.items.len;
        const asked = try page.tell("Runtime.evaluate", .{ .expression = "debugger; 'over'" });
        _ = try page.hears("Debugger.paused", next, &.{});
        _ = try page.ok("Debugger.resume", .{});
        try testing.expectEqualStrings("over", cdp.stringAt(fx.rec.at(try page.answerAt(asked)), "result.result.value").?);
    };
}

test "a page that stands at a breakpoint stays there where its client takes it to a place in it" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try stays(pages_in);
    }
}

fn stays(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try stand(page);
    const from = fx.rec.log.items.len;
    _ = try page.ok("Page.navigate", .{ .url = try page.format("{s}/page#part", .{fx.origin}) });
    _ = try page.hears("Page.navigatedWithinDocument", from, &.{});
    try comesTo(page, "page#part ");
    try testing.expectEqual(0, fx.rec.countEvents("Debugger.resumed", page.session, from, &.{}));
    // The next one that it comes to is the client's.
    const next = fx.rec.log.items.len;
    _ = try page.ok("Debugger.resume", .{});
    _ = try page.hears("Debugger.paused", next, &.{});
    _ = try page.ok("Debugger.resume", .{});
    try comesTo(page, "page#part  went on to its end");
}
