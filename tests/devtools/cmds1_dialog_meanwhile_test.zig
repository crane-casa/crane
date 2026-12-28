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
