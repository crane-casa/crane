//! An MCP tool whose page is closed while it waits ends then, and says so (GitHub #1346): nothing answers for the page any more, and the
//! call waited for its whole time limit, which it then named as the reason. DevTools tells the server that the page's session is over.
//!
//! No test here looks at a clock: a call that waited out its limit has another text.

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;

test "a call whose page is closed ends as the page goes" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    for ([_][]const u8{
        // By itself, and by the page that opened it.
        "() => { setTimeout(() => close()); return new Promise(() => {}); }",
        "() => { const other = open('about:blank'); other.setTimeout(() => close()); return new Promise(() => {}); }",
    }) |function| {
        errdefer std.debug.print("after {s}\n", .{function});
        const opened = try h.tool("new_page", "{\"url\":\"about:blank\"}");
        try testing.expect(!opened.is_error);
        const id = h.hold().selected.?.id;
        h.letGo();
        // The limit is there to give up at: under the launcher's own for a test.
        const r = try h.tool("evaluate_script", try std.fmt.allocPrint(a, "{{\"pageId\":{d},\"timeout\":120000,\"waitForStableDom\":false,\"function\":{f}}}", .{ id, std.json.fmt(function, .{}) }));
        const text = "Error: The page was closed before the tool was done.";
        try testing.expectEqualStrings(text, r.text[0..@min(text.len, r.text.len)]);
        try testing.expect(r.is_error);
    }
    // The server goes on, with the page that is left.
    const r = try h.tool("evaluate_script", "{\"pageId\":1,\"waitForStableDom\":false,\"function\":\"() => 1 + 1\"}");
    try testing.expectEqualStrings("Script ran on page and returned:\n```json\n2\n```", r.text[0..@min(46, r.text.len)]);
}
