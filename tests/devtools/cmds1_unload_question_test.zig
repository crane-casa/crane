//! A client's Page.navigate whose page asks whether it may be left has an answer, whatever becomes of the question (GitHub #1864): the
//! client says no, on its own session or on another; or it asks for something else meanwhile - another address, a reload, a step of the
//! history, a stop, the close of the page - which the question does not hold up. It is `net::ERR_ABORTED`, and the client goes on.
//!
//! Chrome 160 (wpt-results/lanes/cmds1/evidence/hunt/stays.py) answers the first command so in each of these, but for a frame's that
//! another command of its page follows. Its question stays open there, and the next answer to it is the later command's; here it goes with
//! its navigation, and a later command that has one to ask opens its own ([ruling cmds1-63]). Firefox and Safari have no DevTools protocol
//! of their own to ask.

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
    .{ "/page", "<!doctype html><title>page</title><iframe id=f src=/plain></iframe>", "" },
    .{ "/plain", "<!doctype html><title>plain</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/third", "<!doctype html><title>third</title>", "" },
};

/// The page at /page, which it came to from /first, and whose frame, or which itself, asks its user before it is left. The navigable that
/// asks.
fn arrive(page: Tab, in_frame: bool) ![]const u8 {
    try page.go("/first");
    try page.go("/page");
    const tree = try page.ok("Page.getFrameTree", .{});
    const frame = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    const asks = "here = 1, {s}.onbeforeunload = event => event.preventDefault(), 'asks'";
    const said = try page.ok("Runtime.evaluate", .{ .expression = try page.format(asks, .{if (in_frame) "f.contentWindow" else "window"}), .userGesture = true });
    try testing.expectEqualStrings("asks", cdp.stringAt(said, "result.value").?);
    return if (in_frame) frame else cdp.stringAt(tree, "frameTree.frame.id").?;
}

/// The question of the page of `page` whether it may be left, or closed, at or after `from`.
fn asked(page: Tab, from: usize) !usize {
    return page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
}

fn went(page: Tab, id: i64, error_text: ?[]const u8) !void {
    const answer = page.fx.rec.at(try page.answerAt(id));
    errdefer std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
    const said = cdp.stringAt(answer, "result.errorText");
    if (error_text) |text| try testing.expectEqualStrings(text, said orelse return error.NoError) else try testing.expectEqual(null, said);
    try testing.expect(cdp.stringAt(answer, "result.frameId") != null);
}

const place = "location.pathname + location.hash + (window.here ? ' as before' : '')";

fn isAt(page: Tab, where: []const u8) !void {
    try page.expect(where, place);
}

/// The page is at `where` at last.
fn comesTo(page: Tab, where: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(where)) {
        const said = try page.ask("Runtime.evaluate", .{ .expression = place });
        if (std.mem.eql(u8, cdp.stringAt(said, "result.result.value") orelse "", where)) return;
        std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    }
    return error.NeverThere;
}

fn navigate(page: Tab, frame: []const u8, path: []const u8) !i64 {
    return page.tell("Page.navigate", .{ .url = try page.format("{s}{s}", .{ page.fx.origin, path }), .frameId = frame });
}

test "a navigation that the page's user does not let go is answered, on whichever session the no comes, and the page is as it was" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try isHeldBack(pages_in);
    }
}

fn isHeldBack(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    for ([_]bool{ false, true }) |in_frame| for ([_]Tab{ page, other }) |who| {
        errdefer std.debug.print("in a frame: {}, by another session: {}\n", .{ in_frame, who.session.ptr != page.session.ptr });
        const frame = try arrive(page, in_frame);
        var from = fx.rec.log.items.len;
        const stays = try navigate(page, frame, "/other");
        _ = try asked(page, from);
        _ = try who.ok("Page.handleJavaScriptDialog", .{ .accept = false });
        try went(page, stays, "net::ERR_ABORTED");
        try isAt(page, "/page as before");
        from = fx.rec.log.items.len;
        const goes = try navigate(page, frame, "/other");
        _ = try asked(page, from);
        _ = try who.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        try went(page, goes, null);
        // (The page has nothing more to ask as the next round begins.)
        _ = try page.ok("Runtime.evaluate", .{ .expression = "onbeforeunload = null" });
    };
}

/// What a client asks for beside the question, whether the page has one to ask then, and where the page is in the end.
const Next = struct {
    method: []const u8,
    url: ?[]const u8 = null,
    back: bool = false,
    asks: bool = false,
    to: []const u8,
};

const nexts = [_]Next{
    .{ .method = "Page.navigate", .url = "/third", .asks = true, .to = "/third" },
    .{ .method = "Page.navigate", .url = "/page#part", .to = "/page#part as before" },
    .{ .method = "Page.reload", .asks = true, .to = "/page" },
    .{ .method = "Page.navigateToHistoryEntry", .back = true, .asks = true, .to = "/first" },
    .{ .method = "Page.stopLoading", .to = "/page as before" },
};

test "a navigation whose question is open is answered as its client asks for something else, which goes on" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try isPassed(pages_in);
    }
}

fn isPassed(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    for (nexts) |next| for ([_]Tab{ page, other }) |who| {
        errdefer std.debug.print("{s}, by another session: {}\n", .{ next.method, who.session.ptr != page.session.ptr });
        const top = try arrive(page, false);
        const history = try page.ok("Page.getNavigationHistory", .{});
        const before = cdp.at(history, "entries").?.array.items[@intCast(cdp.at(history, "currentIndex").?.integer - 1)];
        const from = fx.rec.log.items.len;
        const first = try navigate(page, top, "/other");
        const question = try asked(page, from);
        const second = if (next.url) |url|
            try navigate(who, top, url)
        else if (next.back)
            try who.tell(next.method, .{ .entryId = cdp.at(before, "id").?.integer })
        else
            try who.tell(next.method, .{});
        try went(page, first, "net::ERR_ABORTED");
        const closed = try page.hears("Page.javascriptDialogClosed", question, &.{});
        try testing.expect(!cdp.at(fx.rec.at(closed), "params.result").?.bool);
        if (next.asks) {
            _ = try asked(page, closed);
            _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        }
        const answer = fx.rec.at(try who.answerAt(second));
        try testing.expect(cdp.at(answer, "result") != null and cdp.at(answer, "result.errorText") == null);
        try comesTo(page, next.to);
        _ = try page.ok("Runtime.evaluate", .{ .expression = "onbeforeunload = null" });
    };
}

test "Page.close goes by what its page asks, and by the page's script, and asks its own question once" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try closes(pages_in);
    }
}

fn closes(pages_in: PagesIn) !void {
    // What the page stands in as it is closed, and whether it asks then.
    for ([_]struct { []const u8, bool }{ .{ "", true }, .{ "alert('?')", false }, .{ "String([confirm(1), confirm(2)])", false }, .{ "for (;;) (() => 0)();", false } }) |standing| {
        errdefer std.debug.print("in '{s}'\n", .{standing[0]});
        // (A page that loops is stopped when its time is over.)
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = if (std.mem.startsWith(u8, standing[0], "for")) 1 else @import("give_up").floor_ms };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        const page = try Tab.first(&fx).opened("/page", null);
        _ = try page.ok("Runtime.enable", .{});
        const top = try arrive(page, false);
        var from = fx.rec.log.items.len;
        const first = if (standing[1])
            try navigate(page, top, "/other")
        else
            try page.tell("Runtime.evaluate", .{ .expression = try page.format("onbeforeunload = null; console.log('runs'); {s}", .{standing[0]}) });
        _ = if (std.mem.startsWith(u8, standing[0], "for")) try page.hears("Runtime.consoleAPICalled", from, &.{}) else try page.hears("Page.javascriptDialogOpening", from, &.{});
        const closing = try page.tell("Page.close", .{});
        try testing.expect(cdp.at(fx.rec.at(try page.answerAt(closing)), "result") != null);
        if (standing[1]) {
            try went(page, first, "net::ERR_ABORTED");
            const closed = try page.hears("Page.javascriptDialogClosed", from, &.{});
            const question = try asked(page, closed);
            // Its user says no; and then to a close that is asked for twice, yes.
            _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = false });
            try isAt(page, "/page as before");
            from = fx.rec.log.items.len;
            _ = try page.ok("Page.close", .{});
            const again = try asked(page, @max(from, question + 1));
            _ = try page.ok("Page.close", .{});
            // A stop is no answer to it.
            _ = try page.ok("Page.stopLoading", .{});
            _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
            const said = try page.hears("Page.javascriptDialogClosed", again, &.{});
            try testing.expect(cdp.at(fx.rec.at(said), "params.result").?.bool);
        }
        _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        // Nothing more was asked of the client than what it has heard of here.
        const loops = std.mem.startsWith(u8, standing[0], "for");
        try testing.expectEqual(@intFromBool(!loops), fx.rec.countEvents("Page.javascriptDialogOpening", page.session, from, &.{}));
    }
}
