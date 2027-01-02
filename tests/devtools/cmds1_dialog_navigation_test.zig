//! A client takes a page elsewhere while the page stands in a dialog (GitHub #1897): its navigation, its reload and its history step
//! answer the dialog no, as closing the tab does, the sessions hear Page.javascriptDialogClosed, and the page goes. The command waited
//! behind the dialog, for good where nobody was left to answer it.
//!
//! Chrome 160 answers the command at once in each of the cases of the first test, and the page goes; a page that has more to ask, or
//! that never stops, says nothing more there within five seconds. Firefox and Safari have no DevTools protocol of their own to ask.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Harness = @import("mcp1_harness.zig").Harness;

const pages = [_]events.Page{
    .{ "/first", "<!doctype html><title>first</title>", "" },
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

/// Where a client takes the page, and how.
const Way = struct {
    method: []const u8,
    /// The address, or how far in the history.
    url: ?[]const u8 = null,
    step: i64 = 0,
    /// Where the page is then, and whether it is the document of before.
    to: []const u8,

    /// As a client does it: one that goes back asks for the history first, beside the dialog too.
    fn begin(self: Way, session: Tab) !i64 {
        return self.beginTo(session, if (self.step == 0) null else try self.entry(session));
    }

    fn beginTo(self: Way, session: Tab, entry_id: ?i64) !i64 {
        if (self.url) |url| return session.tell(self.method, .{ .url = try session.format("{s}{s}", .{ session.fx.origin, url }) });
        return if (entry_id) |id| session.tell(self.method, .{ .entryId = id }) else session.tell(self.method, .{});
    }

    /// The history's entry that it goes to.
    fn entry(self: Way, session: Tab) !i64 {
        const history = try session.ok("Page.getNavigationHistory", .{});
        const index = cdp.at(history, "currentIndex").?.integer + self.step;
        return cdp.at(cdp.at(history, "entries").?.array.items[@intCast(index)], "id").?.integer;
    }
};

const ways = [_]Way{
    .{ .method = "Page.navigate", .url = "/other", .to = "/other" },
    .{ .method = "Page.navigate", .url = "/page#part", .to = "/page#part as before" },
    .{ .method = "Page.reload", .to = "/page" },
    .{ .method = "Page.navigateToHistoryEntry", .step = -1, .to = "/first" },
};

/// The page at /page, which it came to from /first.
fn arrive(page: Tab) !void {
    try page.go("/first");
    try page.go("/page");
    try page.run("var here = 1");
}

/// `way`'s command `id` has done what it is there for.
fn went(page: Tab, session: Tab, id: i64, way: Way) !void {
    const answer = page.fx.rec.at(try session.answerAt(id));
    if (cdp.at(answer, "error") != null or cdp.at(answer, "result.errorText") != null) {
        std.debug.print("{s}: {f}\n", .{ way.method, std.json.fmt(answer, .{}) });
        return error.CommandFailed;
    }
    const waiting: give_up.Deadline = .default();
    while (waiting.on(way.to)) {
        const said = try page.ask("Runtime.evaluate", .{ .expression = "location.pathname + location.hash + (window.here ? ' as before' : '')" });
        if (std.mem.eql(u8, cdp.stringAt(said, "result.result.value") orelse "", way.to)) return;
        std.Io.sleep(testing.io, .fromMilliseconds(2), .awake) catch {};
    }
    return error.NeverThere;
}

/// How many of the events `method` came to `session` since `from`.
fn told(session: Tab, method: []const u8, from: usize) usize {
    var count: usize = 0;
    var at = from;
    while (session.fx.rec.eventIndex(method, session.session, at, &.{})) |index| : (at = index + 1) count += 1;
    return count;
}

test "a client's navigation, reload and history step answer the page's open dialog no, and the page goes" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    _ = try other.ok("Page.enable", .{});
    for ([_]struct { []const u8, []const u8 }{ .{ "alert('?')", "undefined" }, .{ "confirm('?')", "false" }, .{ "prompt('?', 'yes')", "null" } }) |dialog| {
        for (ways) |way| for ([_]Tab{ page, other }) |session| {
            errdefer std.debug.print("{s} beside {s}, by {s} session\n", .{ way.method, dialog[0], if (session.session.ptr == page.session.ptr) "the page's own" else "another" });
            try arrive(page);
            const from = fx.rec.log.items.len;
            const asking = try page.tell("Runtime.evaluate", .{ .expression = try page.format("String({s})", .{dialog[0]}) });
            _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
            const going = try way.begin(session);
            try went(page, session, going, way);
            for ([_]Tab{ page, other }) |each| {
                const closed = fx.rec.at(try each.hears("Page.javascriptDialogClosed", from, &.{}));
                try testing.expect(!cdp.at(closed, "params.result").?.bool);
            }
            // The script went on with a no, unless its page was gone by then.
            const said = fx.rec.at(try page.answerAt(asking));
            if (cdp.stringAt(said, "result.result.value")) |value| try testing.expectEqualStrings(dialog[1], value);
        };
    }
}

test "what a page asks while a client takes it elsewhere is answered no, and no session hears of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    _ = try other.ok("Page.enable", .{});
    for (ways) |way| {
        errdefer std.debug.print("{s}\n", .{way.method});
        try arrive(page);
        const from = fx.rec.log.items.len;
        // Three in one script, and one in each of two that wait for it.
        const asking = [_]i64{
            try page.tell("Runtime.evaluate", .{ .expression = "String([confirm(1), confirm(2), confirm(3)])" }),
            try page.tell("Runtime.evaluate", .{ .expression = "String(confirm(4))" }),
            try other.tell("Runtime.evaluate", .{ .expression = "String(confirm(5))" }),
        };
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
        try went(page, page, try way.begin(page), way);
        for (asking, [_]Tab{ page, page, other }, [_][]const u8{ "false,false,false", "false", "false" }) |id, session, no| {
            const said = fx.rec.at(try session.answerAt(id));
            if (cdp.stringAt(said, "result.result.value")) |value| try testing.expectEqualStrings(no, value);
        }
        for ([_]Tab{ page, other }) |each| for ([_][]const u8{ "Page.javascriptDialogOpening", "Page.javascriptDialogClosed" }) |method| {
            try testing.expectEqual(1, told(each, method, from));
        };
        // The next page's dialogs are the sessions' again.
        const next = fx.rec.log.items.len;
        const asked = try page.tell("Runtime.evaluate", .{ .expression = "String(confirm(6))" });
        _ = try page.hears("Page.javascriptDialogOpening", next, &.{});
        _ = try other.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        try testing.expectEqualStrings("true", cdp.stringAt(fx.rec.at(try page.answerAt(asked)), "result.result.value").?);
    }
}

test "a page whose script never ends, and one that asks without end, are taken elsewhere by a navigation, a reload and a history step" {
    var fx: events.Fixture = .{ .limits = .{ .busy_ms = 100 } };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    for ([_][]const u8{ "for (;;) alert('?')", "console.log('runs'); for (;;) (() => 0)();" }) |script| for (ways) |way| {
        errdefer std.debug.print("{s} beside {s}\n", .{ way.method, script });
        try arrive(page);
        // Beside a script that runs nothing is answered but what stops it.
        const entry_id = if (way.step == 0) null else try way.entry(page);
        _ = try page.ok("Runtime.enable", .{});
        const from = fx.rec.log.items.len;
        const running = try page.tell("Runtime.evaluate", .{ .expression = script });
        _ = try page.hears(if (script[0] == 'c') "Runtime.consoleAPICalled" else "Page.javascriptDialogOpening", from, &.{});
        try went(page, page, try way.beginTo(page, entry_id), way);
        _ = try page.answerAt(running);
        try testing.expect(told(page, "Page.javascriptDialogOpening", from) <= 1);
    };
}

test "a client's navigation answers no to a page that asks whether it may be left, and the page asks again of the new address" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try arrive(page);
    const from = fx.rec.log.items.len;
    _ = try page.says("onbeforeunload = event => event.preventDefault(), setTimeout(() => location.href = '/first'), 1");
    const first = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
    const going = try ways[0].begin(page);
    const closed = try page.hears("Page.javascriptDialogClosed", first, &.{});
    try testing.expect(!cdp.at(fx.rec.at(closed), "params.result").?.bool);
    _ = try page.hears("Page.javascriptDialogOpening", closed, &.{.{ .path = "params.type", .equals = "beforeunload" }});
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    try went(page, page, going, ways[0]);
}

test "a client's navigation leaves the dialog of another tab open" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try arrive(page);
    const beside = try page.beside("/page");
    _ = try beside.ok("Page.enable", .{});
    const from = fx.rec.log.items.len;
    const asking = try page.tell("Runtime.evaluate", .{ .expression = "String(confirm('?'))" });
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
    const going = try ways[0].begin(beside);
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    try testing.expectEqualStrings("true", cdp.stringAt(fx.rec.at(try page.answerAt(asking)), "result.result.value").?);
    try went(beside, beside, going, ways[0]);
}

/// The agent's page asks `confirm('?')`, and nobody answers: between two calls, for a tool that runs answers the dialogs that it meets.
fn asks(h: *Harness) !void {
    try h.evaluateBetweenCalls("setTimeout(() => confirm('?'))");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("an open dialog")) {
        try h.settle(50);
        const listed = try h.tool("list_pages", "{}");
        if (std.mem.startsWith(u8, listed.text, "# Open dialog")) return;
    }
    return error.NoDialog;
}

test "a page that is in a dialog before the agent's first call to it is asked nothing that waits for the dialog, and is set up once that is gone" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try asks(&h);
    const sent = sent: {
        defer h.letGo();
        break :sent h.hold().client.next_id;
    };
    const looks = try h.tool("take_snapshot", "{\"pageId\":1}");
    try testing.expect(std.mem.indexOf(u8, looks.text, "A dialog is open (confirm: ?).") != null);
    {
        defer h.letGo();
        try testing.expectEqual(sent, h.hold().client.next_id);
    }
    const answers = try h.tool("handle_dialog", "{\"pageId\":1,\"action\":\"dismiss\"}");
    try testing.expect(std.mem.startsWith(u8, answers.text, "Successfully dismissed the dialog"));
    const runs = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => 6 * 7\"}");
    try testing.expect(std.mem.indexOf(u8, runs.text, "42") != null);
    defer h.letGo();
    const page = h.hold().pages.items[0];
    try testing.expect(page.focus_emulated and page.debugger_session_id != null);
}

test "an agent's navigate_page takes a page elsewhere that stands in a dialog" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try asks(&h);
    const r = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"about:blank#there\",\"timeout\":120000}");
    const text = "Successfully navigated to about:blank#there.";
    try testing.expectEqualStrings(text, r.text[0..@min(text.len, r.text.len)]);
    try testing.expect(std.mem.indexOf(u8, r.text, "# Open dialog") == null);
}
