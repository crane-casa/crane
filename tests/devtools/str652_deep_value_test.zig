//! A value of a page's that nests past 300 levels, read by a client (GitHub
//! #845). V8's inspector ended the process when it wrote such an answer, so a
//! script that reads a page as nested objects did it on a page 150 elements
//! deep, and a page that logs a nested array did it to the agent that asked for
//! the message.

const std = @import("std");
const testing = std.testing;
const CdpHarness = @import("cdpd1_harness.zig").Harness;
const McpHarness = @import("mcp1_harness.zig").Harness;

test "a page 400 elements deep is read as nested objects" {
    var h: CdpHarness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const expression =
        \\(() => {
        \\  let at = document.body;
        \\  for (let i = 1; i < 400; i++) at = at.appendChild(document.createElement('p'));
        \\  const read = element => ({ tag: element.tagName, children: [...element.children].map(read) });
        \\  return read(document.body);
        \\})()
    ;
    const params = try std.fmt.allocPrint(h.arena(), "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})});
    const answer = try h.call("Runtime.evaluate", params);
    var at = answer.object.get("result").?.object.get("value").?.object;
    var depth: usize = 1;
    while (at.get("children").?.array.items.len > 0) : (depth += 1) at = at.get("children").?.array.items[0].object;
    try testing.expectEqual(@as(usize, 400), depth);
    try testing.expectEqualStrings("P", at.get("tag").?.string);
}

test "a page that logs an array of 400 levels does not end the browser of the agent that asks for the message" {
    var h: McpHarness = .{};
    try h.start();
    defer h.stop();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<script>let a = []; for (let i = 1; i < 400; i++) a = [a]; console.log(a)</script>\"}");
    const message = try h.tool("get_console_message", "{\"pageId\":1,\"msgid\":1}");
    try testing.expect(!message.is_error);
    const nested: [400]u8 = @splat('[');
    try testing.expect(std.mem.find(u8, message.text, &nested) != null);
}
