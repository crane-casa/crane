//! An agent's click on a link whose address is a script that gives nothing, and
//! whose handler goes to another page (GitHub #954): through the MCP server's
//! `click`, and through CDP. It went nowhere: following the link ended the
//! navigation that the click had started (tests/html/
//! str652_javascript_links_test.zig has the rule and its other cases).

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
const events = @import("page_events.zig");

const pages = [_]events.Page{
    .{ "/menu", events.markup("menu", "<a id=go href=\"javascript:void(0)\" onclick=\"location.href='/next'\">Next page</a>"), "" },
    .{ "/next", events.markup("next", ""), "" },
};

test "the MCP server's click on a link with a script for its address goes to the page that the link's handler asks for" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    const site = try events.Site.start(testing.allocator, &pages);
    defer site.stop();
    var r = try h.tool("navigate_page", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/menu\"}}", .{site.listener.port()}));
    try testing.expect(!r.is_error);
    r = try h.tool("take_snapshot", "{\"pageId\":1}");
    const line = std.mem.indexOf(u8, r.text, "link \"Next page\"") orelse return error.NoLink;
    const from = std.mem.lastIndexOf(u8, r.text[0..line], "uid=").? + "uid=".len;
    const uid = r.text[from..][0..std.mem.indexOfScalar(u8, r.text[from..], ' ').?];
    r = try h.tool("click", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"uid\":\"{s}\"}}", .{uid}));
    // It goes on with "Page navigated to ..." when the page came while it waited.
    try testing.expect(!r.is_error);
    try testing.expect(std.mem.startsWith(u8, r.text, "Successfully clicked on the element"));
    r = try h.tool("wait_for", "{\"pageId\":1,\"text\":[\"next\"],\"timeout\":5000}");
    r = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => location.pathname\"}");
    try testing.expectEqualStrings("Script ran on page and returned:\n```json\n\"/next\"\n```", r.text);
}

test "a mouse click on the same link over CDP, and one that a script makes" {
    var f: events.Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/menu");
    const at = try f.evaluate("(r => (r.x + r.width / 2) + ',\"y\":' + (r.y + r.height / 2))(document.getElementById('go').getBoundingClientRect())");
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| {
        const arena = f.arena_state.allocator();
        _ = try f.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"{s}\",\"x\":{s},\"button\":\"left\",\"clickCount\":1}}", .{ kind, at }));
    }
    try f.settle();
    try testing.expectEqualStrings("/menu menu, */next next", try f.history());
    try f.navigate("/menu");
    try f.run("document.getElementById('go').click()");
    try testing.expectEqualStrings("/menu menu, /next next, /menu menu, */next next", try f.history());
}
