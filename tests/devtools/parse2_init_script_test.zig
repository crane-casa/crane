//! GitHub #887 (lane parse2): navigate_page's `initScript` - the MCP server's own way to ask for a new-document script
//! (chrome-devtools-mcp v1.13.0, src/tools/pages.ts) - in a page with frames of its origin. A `const` can be declared
//! once in a Window: where the script runs twice, the second run is "Identifier has already been declared".

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
/// "/" has a frame of "/frame.html".
const Site = @import("cdpr_replay.zig").Site;

test "navigate_page's initScript runs once in each frame's Window: one on its way to its page, one that stays at about:blank, and one that a script reached on the way" {
    const site = try Site.start(testing.allocator);
    defer site.stop();
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    var url_buffer: [64]u8 = undefined;
    const init_script =
        \\const once = location.pathname; (globalThis.ran ??= []).push(once);
        \\if (self === top) addEventListener('DOMContentLoaded', () => {
        \\  document.body.append(document.createElement('iframe'));
        \\  const reached = document.createElement('iframe'); reached.src = '/frame.html';
        \\  document.body.append(reached); reached.contentWindow.mark = 'reached';
        \\});
    ;
    const arguments = try std.json.Stringify.valueAlloc(testing.allocator, .{ .pageId = 1, .url = try site.url(&url_buffer, "/"), .initScript = init_script }, .{});
    defer testing.allocator.free(arguments);
    var r = try h.tool("navigate_page", arguments);
    try testing.expect(!r.is_error);

    r = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => [...document.querySelectorAll('iframe')].map((f) => f.contentWindow.eval('[...ran, globalThis.mark].join()'))\"}");
    try testing.expectEqualStrings("Script ran on page and returned:\n```json\n[\"/frame.html,\",\"blank,\",\"blank,reached\"]\n```", r.text);
    r = try h.tool("list_console_messages", "{\"pageId\":1}");
    try testing.expectEqualStrings("## Console messages\n<no console messages found>", r.text);
}
