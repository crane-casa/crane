//! JSON that a page or a client nests deep, on its way through the MCP server
//! (GitHub #841). std.json.Stringify counts the values it is in, up to 256, and
//! ends the process at the next one, in a release too; a page's schema that leads
//! back to itself had no end but the stack's.

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;

test "a snapshot of a page 600 levels deep is answered as structured content" {
    var h: Harness = .{ .options = .{ .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<title>T</title><body>\"}");
    try h.evaluateBetweenCalls(
        \\{
        \\  let at = document.body;
        \\  for (let i = 0; i < 600; i++) {
        \\    at = at.appendChild(document.createElement('div'));
        \\    at.tabIndex = 0;
        \\    at.setAttribute('aria-label', 'g');
        \\  }
        \\  at.appendChild(document.createElement('button')).textContent = 'deep';
        \\}
    );
    const answer = try h.send("tools/call", "{\"name\":\"take_snapshot\",\"arguments\":{\"pageId\":1}}");
    var at = answer.object.get("result").?.object.get("structuredContent").?.object.get("snapshot").?.object;
    var levels: usize = 1;
    while (at.get("children")) |children| : (levels += 1) at = children.array.items[children.array.items.len - 1].object;
    // The page, 600 elements and the button.
    try testing.expectEqual(@as(usize, 602), levels);
    try testing.expectEqualStrings("button", at.get("role").?.string);
    try testing.expectEqualStrings("deep", at.get("name").?.string);
}

/// Give the page one tool, `t`, in place of the one it had: its inputSchema and
/// what it does, both script.
fn openTool(h: *Harness, input_schema: []const u8, execute: []const u8) !void {
    const source = try std.fmt.allocPrint(h.arena.allocator(),
        \\if (!window.tools) window.addEventListener('devtoolstooldiscovery', event => event.respondWith({{ name: 'F', description: 'T', tools: window.tools }}));
        \\window.tools = [{{ name: 't', description: 'd', inputSchema: {s}, execute: {s} }}];
    , .{ input_schema, execute });
    try h.evaluateBetweenCalls(source);
}

/// What `t` answers with `params`, a JSON text.
fn callTool(h: *Harness, params: []const u8) !struct { text: []const u8, is_error: bool } {
    const arguments = try std.fmt.allocPrint(h.arena.allocator(), "{{\"pageId\":1,\"toolName\":\"t\",\"params\":{f}}}", .{std.json.fmt(params, .{})});
    const answer = try h.tool("execute_3p_developer_tool", arguments);
    return .{ .text = answer.text, .is_error = answer.is_error };
}

/// `levels` arrays in one another, as JSON text.
fn arrays(h: *Harness, levels: usize) ![]const u8 {
    const text = try h.arena.allocator().alloc(u8, 2 * levels);
    @memset(text[0..levels], '[');
    @memset(text[levels..], ']');
    return text;
}

const any_object = "{ type: 'object', properties: {} }";

test "what a page's tool returns is answered at any depth" {
    var h: Harness = .{ .options = .{ .category_experimental_third_party = true } };
    try h.start();
    defer h.stop();
    try openTool(&h, any_object, "() => { let a = []; for (let i = 1; i < 300; i++) a = [a]; return a; }");
    const nested = try callTool(&h, "{}");
    try testing.expect(!nested.is_error);
    // Indented, as the reference prints it: a line for each bracket, the
    // innermost two on one.
    try testing.expect(std.mem.startsWith(u8, nested.text, "[\n  [\n    [\n"));
    try testing.expectEqual(@as(usize, 599), std.mem.count(u8, nested.text, "\n") + 1);

    // More than the page's own JSON.stringify takes: its error is the answer.
    try openTool(&h, any_object, "() => { let a = []; for (let i = 1; i < 100_000; i++) a = [a]; return a; }");
    const past = try callTool(&h, "{}");
    try testing.expect(past.is_error);
    try testing.expectEqualStrings("Error: Maximum call stack size exceeded", past.text);

    // A page can answer such a text all the same.
    try openTool(&h, any_object, "() => { JSON.stringify = value => `{\"hasResult\":true,\"stashed\":0,\"result\":\"${'['.repeat(100_000)}${']'.repeat(100_000)}\"}`; return 1; }");
    const deep = try callTool(&h, "{}");
    try testing.expect(!deep.is_error);
    try testing.expectEqualStrings(try arrays(&h, 100_000), deep.text);
}

test "a tool's schema is listed at any depth, and one that leads back to itself ends the call, not the server" {
    var h: Harness = .{ .options = .{ .category_experimental_third_party = true } };
    try h.start();
    defer h.stop();
    try openTool(&h, "(() => { let s = { type: 'object' }; for (let i = 1; i < 400; i++) s = { type: 'object', properties: { a: s } }; return s; })()", "() => 1");
    const listed = try h.tool("list_3p_developer_tools", "{\"pageId\":1}");
    try testing.expect(!listed.is_error);
    try testing.expectEqual(@as(usize, 400), std.mem.count(u8, listed.text, "\"type\":\"object\""));

    try openTool(&h, "{ $ref: '#' }", "() => 1");
    const endless = try callTool(&h, "{\"a\":1}");
    try testing.expect(endless.is_error);
    try testing.expectEqualStrings("Error: The inputSchema of tool t nests too deep to check the parameters with, or refers to itself without end", endless.text);
}

test "a tool gets parameters as deep as V8 reads a command, and deeper ones are refused at once" {
    var h: Harness = .{ .options = .{ .category_experimental_third_party = true } };
    try h.start();
    defer h.stop();
    try openTool(&h, any_object, "parameters => { let levels = 1; for (let at = parameters.x; Array.isArray(at); at = at[0]) levels++; return levels; }");
    const a = h.arena.allocator();
    const most = try callTool(&h, try std.fmt.allocPrint(a, "{{\"x\":{s}}}", .{try arrays(&h, 295)}));
    try testing.expectEqualStrings("296", most.text);
    const more = try callTool(&h, try std.fmt.allocPrint(a, "{{\"x\":{s}}}", .{try arrays(&h, 296)}));
    try testing.expect(more.is_error);
    try testing.expectEqualStrings("Error: Invalid parameters for tool t: they nest more than 296 levels deep", more.text);
}

test "a message whose id is no id is an invalid request, whatever is in it" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    for ([_][]const u8{ "[]", "{\"a\":1}", "true", try arrays(&h, 300), try arrays(&h, 100_000) }) |id| {
        const answer = try h.mcp_server.handle(a, try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"method\":\"ping\"}}", .{id}));
        try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid Request\"}}", answer.?);
    }
    for ([_][]const u8{ "7", "\"seven\"", "null" }) |id| {
        const answer = try h.mcp_server.handle(a, try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"method\":\"ping\"}}", .{id}));
        try testing.expectEqualStrings(try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{}}}}", .{id}), answer.?);
    }
}

test "a member of a cookie's that nobody knows is left out, whatever is in it" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    defer h.letGo();
    const client = &h.hold().client;
    const params = try std.fmt.allocPrint(h.arena.allocator(), "{{\"cookies\":[{{\"name\":\"a\",\"value\":\"b\",\"url\":\"https://str652.test/\",\"path\":\"/p\",\"httpOnly\":true,\"expires\":4102444800.5,\"other\":{s}}}]}}", .{try arrays(&h, 300)});
    {
        var answer = try client.call("Storage.setCookies", params, "", 30_000);
        defer answer.deinit();
        try testing.expect(answer.result() != null);
    }
    var answer = try client.call("Storage.getCookies", "{}", "", 30_000);
    defer answer.deinit();
    const cookies = answer.result().?.object.get("cookies").?.array.items;
    try testing.expectEqual(@as(usize, 1), cookies.len);
    // The members it knows are the cookie's still.
    const cookie = cookies[0].object;
    try testing.expectEqualStrings("b", cookie.get("value").?.string);
    try testing.expectEqualStrings("/p", cookie.get("path").?.string);
    try testing.expect(cookie.get("httpOnly").?.bool);
    // With a time it expires, no session cookie.
    try testing.expect(!cookie.get("session").?.bool);
}
