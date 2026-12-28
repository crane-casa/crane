//! A page opens a dialog while a tool of the MCP server's is at work on it (GitHub #1848). The page stands then until somebody answers the
//! dialog, which is for the client to do: the tool ends, and says which dialog it is. It waited for the page until its own time was up.
//!
//! No test here looks at a clock: a tool that waited its time out has another text, and what has a limit of its own has one that is there to
//! give up at. (chrome-devtools-mcp waits, as Puppeteer does. Chrome, Firefox and Safari have no MCP server.)

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
const Site = @import("mcp_timeout_site.zig").Site;
const give_up = @import("give_up");

const limit = std.fmt.comptimePrint("\"timeout\":{d}", .{give_up.floor_ms});
const dialog = "alert: meanwhile";
const section = "# Open dialog\n" ++ dialog ++ ".\nCall handle_dialog to handle it before continuing.";

/// `said` names the dialog, and how to answer it.
fn names(said: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{said});
    try testing.expect(std.mem.indexOf(u8, said, section) != null);
}

/// The first page says alert('meanwhile') `ms` from now.
fn soon(h: *Harness, ms: u32) !void {
    try h.evaluateBetweenCalls(try std.fmt.allocPrint(h.arena.allocator(), "setTimeout(() => alert('meanwhile'), {d})", .{ms}));
}

fn answer(h: *Harness) !void {
    const said = try h.tool("handle_dialog", "{\"pageId\":1,\"action\":\"accept\"}");
    try testing.expect(!said.is_error);
}

test "a tool that looks into a page until something is there ends when the page opens a dialog, and names it" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    for ([_][2][]const u8{
        .{ "wait_for", "\"text\":[\"never there\"]" },
        .{ "wait_for_event", "\"events\":[{\"type\":\"text\",\"text\":\"never there\"}]" },
        .{ "wait_for_event", "\"events\":[{\"type\":\"request\"}]" },
    }) |call| {
        errdefer std.debug.print("{s} {s}\n", .{ call[0], call[1] });
        try soon(&h, 100);
        const said = try h.tool(call[0], try std.fmt.allocPrint(h.arena.allocator(), "{{\"pageId\":1,{s},{s}}}", .{ limit, call[1] }));
        try names(said.text);
        try testing.expect(said.is_error and std.mem.indexOf(u8, said.text, "A dialog is open (" ++ dialog ++ ")") != null);
        try answer(&h);
    }
    // It is there again for the next tool.
    const after = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => 6 * 7\"}");
    try testing.expect(std.mem.indexOf(u8, after.text, "42") != null);
}

test "a dialog that opens anywhere between a tool's questions to the page ends the tool" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try h.evaluateBetweenCalls("document.body.innerHTML = '<iframe></iframe><p>text'.repeat(200); 1");
    for (0..24) |i| {
        errdefer std.debug.print("after {d} ms\n", .{i});
        try soon(&h, @intCast(i));
        const said = try h.tool("take_snapshot", "{\"pageId\":1}");
        // It came before the snapshot's first question, between two of them, or behind the last one.
        try testing.expect(std.mem.indexOf(u8, said.text, "imeout") == null and std.mem.indexOf(u8, said.text, "timed out") == null);
        if (said.is_error) try names(said.text);
        const open = try h.tool("wait_for_event", "{\"pageId\":1," ++ limit ++ ",\"events\":[{\"type\":\"dialog\"}]}");
        try names(open.text);
        try answer(&h);
    }
}

test "a page that opens a dialog as it loads is navigated to, and the answer names the dialog" {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const arena = h.arena.allocator();
    // Its picture never comes: only the dialog can end the wait for its load.
    const url = try std.fmt.allocPrint(arena, "data:text/html,<title>asks</title><script>setTimeout(() => alert('meanwhile'), 50)</script><img src={s}>", .{try site.url(arena, "/hang?picture")});
    for ([_][]const u8{ try std.fmt.allocPrint(arena, "\"type\":\"url\",\"url\":\"{s}\"", .{url}), "\"type\":\"reload\"" }) |how| {
        errdefer std.debug.print("{s}\n", .{how});
        const said = try h.tool("navigate_page", try std.fmt.allocPrint(arena, "{{\"pageId\":1,{s},{s}}}", .{ limit, how }));
        errdefer std.debug.print("{s}\n", .{said.text});
        try testing.expect(std.mem.startsWith(u8, said.text, "Successfully "));
        try names(said.text);
        try answer(&h);
    }
}

test "a dialog of another page on the same thread ends a tool as the page's own does, and the answer names that page" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const arena = h.arena.allocator();
    const opened = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => { w = open('about:blank'); w.document.write('<title>its own</title>there'); return 1 }\"}");
    errdefer std.debug.print("{s}\n", .{opened.text});
    try testing.expect(std.mem.indexOf(u8, opened.text, "## Opened pages\n2: ") != null);
    // The page that has opened the other one stands in that one's dialog, and that one in its.
    for ([_]struct { asks: u8, held: u8, by: []const u8 }{
        .{ .asks = 2, .held = 1, .by = "w.setTimeout(\"alert('meanwhile')\", 100)" },
        .{ .asks = 1, .held = 2, .by = "setTimeout(() => alert('meanwhile'), 100)" },
    }) |one| for ([_][2][]const u8{
        // The first is at work when the dialog opens.
        .{ "wait_for", "\"text\":[\"never there\"]," ++ limit },
        .{ "take_snapshot", "" },
        .{ "evaluate_script", "\"function\":\"() => 1\"" },
        .{ "get_page_markdown", "" },
        .{ "navigate_page", "\"type\":\"reload\"," ++ limit },
        .{ "press_key", "\"key\":\"Tab\"" },
        .{ "emulate", "\"colorScheme\":\"dark\"" },
    }, 0..) |call, i| {
        errdefer std.debug.print("page {d}: {s} {s}\n", .{ one.held, call[0], call[1] });
        if (i == 0) try h.evaluateBetweenCalls(one.by);
        const said = try h.tool(call[0], try std.fmt.allocPrint(arena, "{{\"pageId\":{d}{s}{s}}}", .{ one.held, if (call[1].len != 0) "," else "", call[1] }));
        errdefer std.debug.print("{s}\n", .{said.text});
        try testing.expect(said.is_error and std.mem.indexOf(u8, said.text, try std.fmt.allocPrint(arena, "A dialog is open on page {d} (" ++ dialog ++ ")", .{one.asks})) != null);
        const way = try std.fmt.allocPrint(arena, "# Open dialog on page {d}\n" ++ dialog ++ ".\nCall handle_dialog with pageId {d} to handle it before continuing.", .{ one.asks, one.asks });
        try testing.expect(std.mem.indexOf(u8, said.text, way) != null);
        if (i != 6) continue;
        // Its dialog is not this page's to answer, and once it is answered, this one is there again.
        const refused = try h.tool("handle_dialog", try std.fmt.allocPrint(arena, "{{\"pageId\":{d},\"action\":\"accept\"}}", .{one.held}));
        try testing.expect(refused.is_error and std.mem.indexOf(u8, refused.text, way) != null);
        const answered = try h.tool("handle_dialog", try std.fmt.allocPrint(arena, "{{\"pageId\":{d},\"action\":\"accept\"}}", .{one.asks}));
        try testing.expect(!answered.is_error);
        const after = try h.tool("evaluate_script", try std.fmt.allocPrint(arena, "{{\"pageId\":{d},\"function\":\"() => 6 * 7\"}}", .{one.held}));
        try testing.expect(std.mem.indexOf(u8, after.text, "42") != null);
    };
}

/// The first page's dialog is open.
fn standing(h: *Harness) !void {
    const open = try h.tool("wait_for_event", "{\"pageId\":1," ++ limit ++ ",\"events\":[{\"type\":\"dialog\"}]}");
    try names(open.text);
}

test "a page that is asked for beside another page's open dialog is not made, and the answer names the dialog at once" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    try soon(&h, 0);
    try standing(&h);
    // Its thread is the one that stands: nobody told of the dialog there, and the tool waited for the new page until its time was up.
    const blank = "\"url\":\"data:text/html,<title>new</title>\"," ++ limit;
    const refused = try h.tool("new_page", "{" ++ blank ++ "}");
    errdefer std.debug.print("{s}\n", .{refused.text});
    if (h.way == .processes) {
        // It has a process of its own, and with that a thread that stands in nothing.
        try testing.expect(!refused.is_error and std.mem.indexOf(u8, refused.text, "\n2: new (") != null);
        return answer(&h);
    }
    try testing.expect(refused.is_error);
    try testing.expect(std.mem.indexOf(u8, refused.text, "A dialog is open on page 1 (" ++ dialog ++ "). Call handle_dialog with pageId 1 to handle it, and then new_page again.") != null);
    const left = try h.tool("list_pages", "{}");
    errdefer std.debug.print("{s}\n", .{left.text});
    try testing.expect(std.mem.indexOf(u8, left.text, "1: about:blank [selected]") != null and std.mem.indexOf(u8, left.text, "\n2: ") == null);
    // A browser context of its own has a thread of its own.
    const apart = try h.tool("new_page", "{\"isolatedContext\":\"apart\"," ++ blank ++ "}");
    errdefer std.debug.print("{s}\n", .{apart.text});
    try testing.expect(!apart.is_error and std.mem.indexOf(u8, apart.text, "[selected]") != null);
    try answer(&h);
    const made = try h.tool("new_page", "{" ++ blank ++ "}");
    errdefer std.debug.print("{s}\n", .{made.text});
    try testing.expect(!made.is_error);
}

/// The client has heard of page `id`.
fn listed(h: *Harness, id: u32) !void {
    const line = try std.fmt.allocPrint(h.arena.allocator(), "\n{d}: ", .{id});
    const waiting: give_up.Deadline = .default();
    while (true) {
        const pages = try h.tool("list_pages", "{}");
        if (std.mem.indexOf(u8, pages.text, line) != null) return;
        errdefer std.debug.print("{s}\n", .{pages.text});
        try waiting.check("the page that was opened");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}

test "a page that is opened by one that says something right after is known to stand with it" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    // The thread goes from the one to the other without a turn for what a client sends.
    try h.evaluateBetweenCalls("setTimeout(() => { open('about:blank'); alert('meanwhile') }, 0)");
    try standing(&h);
    // The server tells of a new page behind what the page that opened it says next (GitHub #2137).
    try listed(&h, 2);
    const said = try h.tool("take_snapshot", "{\"pageId\":2}");
    errdefer std.debug.print("{s}\n", .{said.text});
    try testing.expect(said.is_error and std.mem.indexOf(u8, said.text, "A dialog is open on page 1 (" ++ dialog ++ ")") != null);
    try answer(&h);
    const after = try h.tool("evaluate_script", "{\"pageId\":2,\"function\":\"() => 6 * 7\"}");
    errdefer std.debug.print("{s}\n", .{after.text});
    try testing.expect(std.mem.indexOf(u8, after.text, "42") != null);
}
