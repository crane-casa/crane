//! GitHub #831: an MCP tool whose page runs out of memory ends then, and says so.
//!
//! The browser holds what a crashed tab was asked until the tab is reloaded (crash420_reload_after_crash_test.zig, as in Chrome), and the MCP
//! server waited with it: each call for its whole time limit, 30 seconds, which it then named as the reason. DevTools tells every session of
//! the tab of the crash (Inspector.targetCrashed); the server listens now.
//!
//! No test here looks at a clock: a call that waited out its limit has another text, and each is given one (`limit`) that is there to give up at,
//! since a busy machine takes its time to fill a heap.

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;

const crashed = "Error: The page crashed: its script ran out of memory. Reload it with navigate_page (type \"reload\"), or open another page.";

/// The tabs' memory limit: a loop that keeps what it makes is there in well under a second.
const memory_limit = 48 * 1024 * 1024;

/// A tool's `timeout`, in milliseconds: under the launcher's own for a test.
const limit = "\"timeout\":120000";

const fills_the_heap = "() => { const keep = []; for (let i = 0; ; i++) keep.push({ i, s: 'x' + i }); }";
/// The same in the microtasks behind the function, whose promise never settles.
const fills_it_later = "() => { function step() { return Promise.resolve().then(step); } step(); return new Promise(() => {}); }";

fn call(h: *Harness, name: []const u8, comptime arguments: []const u8, args: anytype, text: []const u8, is_error: bool) !void {
    const r = try h.tool(name, try std.fmt.allocPrint(h.arena.allocator(), "{{\"pageId\":1" ++ arguments ++ "}}", args));
    testing.expectEqualStrings(text, r.text[0..@min(text.len, r.text.len)]) catch |err| {
        std.debug.print("from {s}\n", .{name});
        return err;
    };
    try testing.expectEqual(is_error, r.is_error);
}

test "a call whose page runs out of memory ends with the crash, and so do the next ones, until the page is reloaded" {
    var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit } };
    try h.start();
    defer h.stop();
    for ([_][]const u8{ fills_the_heap, fills_it_later }) |function| {
        errdefer std.debug.print("after {s}\n", .{function});
        try call(&h, "evaluate_script", "," ++ limit ++ ",\"waitForStableDom\":false,\"function\":{f}", .{std.json.fmt(function, .{})}, crashed, true);
        // It is asked nothing more: these wait for nothing.
        try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"", .{}, crashed, true);
        try call(&h, "take_snapshot", "", .{}, crashed, true);
        // What the server recorded of the page is there to read.
        const messages = try h.tool("list_console_messages", "{\"pageId\":1}");
        try testing.expect(!messages.is_error);
        try call(&h, "navigate_page", "," ++ limit ++ ",\"type\":\"reload\"", .{}, "Successfully reloaded the page.", false);
        try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"", .{}, "Script ran on page and returned:\n```json\n2\n```", false);
    }
}

test "a navigation to a page that runs out of memory as it loads ends with the crash, and one to another page brings the tab back" {
    var h: Harness = .{ .config = .{ .js_memory_limit = memory_limit } };
    try h.start();
    defer h.stop();
    try call(&h, "navigate_page", "," ++ limit ++ ",\"url\":\"data:text/html,<title>full</title><script>const keep = []; for (let i = 0; ; i++) keep.push({{ i, s: 'x' + i }});</script>\"", .{}, crashed, true);
    try call(&h, "navigate_page", "," ++ limit ++ ",\"url\":\"data:text/html,<title>back</title>\"", .{}, "Successfully navigated to data:text/html,<title>back</title>.", false);
    try call(&h, "evaluate_script", ",\"waitForStableDom\":false,\"function\":\"() => document.title\"", .{}, "Script ran on page and returned:\n```json\n\"back\"\n```", false);
}
