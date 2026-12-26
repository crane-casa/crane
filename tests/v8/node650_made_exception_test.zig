//! GitHub #928: an exception that a member of the browser's throws, and the page catches.
//!
//! V8 goes over the calls that are under way twice for it: once for its `stack`, and once more for a v8::Message, which says where it was
//! thrown and which nobody reads but the report of an exception that nobody caught. The first of the two says the same, so an exception
//! that the browser made a moment ago is thrown with none (v8_wrapper.cpp "AN EXCEPTION KNOWS WHERE IT WAS THROWN"). What this file pins:
//! - one that the page catches has no message made for it;
//! - one that nobody catches is reported from the same place as before, whatever stood between: a `finally`, a catch that throws it
//!   again, a getter, a callback of the page's, a job;
//! - with Error.stackTraceLimit at 0 it has no calls to go by, and V8 is asked for the message;
//! - a DevTools client that evaluates a call that fails hears where, for V8's inspector has a catch of its own around it;
//! - and what the page does by itself while a client is there, as in every page that Puppeteer opens, is as without one. So is a page
//!   whose browser would let a client in, as each does.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    std.debug.print("the adapter reports no counter named {s}\n", .{name});
    return error.CounterMissing;
}

/// Two kinds of exception, in the frames of each kind of code that V8 has.
fn catchesWithNoMessage(page: *Page) !void {
    const calls = [_][]const u8{ "document.createElement('1')", "document.querySelector('::')", "document.body.appendChild(null)", "document.createTreeWalker()" };
    for (calls) |call| {
        errdefer std.debug.print("{s}\n", .{call});
        const before = try counter("throws_with_no_message");
        var source: [256]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "{{ let n = 0; const f = () => {{ try {{ {s}; }} catch (e) {{ if (e.stack.includes('at f')) n++; }} }}; for (let i = 0; i < 3000; i++) f(); n === 3000 ? 'ok' : String(n) }}", .{call}));
        try testing.expectEqual(before + 3000, try counter("throws_with_no_message"));
    }
}

test "node650: a page that catches what a member threw has V8 go over its calls once" {
    var page = try Page.make();
    defer page.end();
    try catchesWithNoMessage(&page);
}

/// What was reported of the last exception.
const Report = struct {
    count: usize = 0,
    line: u32 = 0,
    column: u32 = 0,
    file: [64]u8 = @splat(0),
    text: [160]u8 = @splat(0),

    fn note(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Report = @ptrCast(@alignCast(host.?));
        const count = self.count + 1;
        self.* = .{ .count = count, .line = info.lineno, .column = info.colno };
        @memcpy(self.file[0..@min(info.filename.len, self.file.len)], info.filename[0..@min(info.filename.len, self.file.len)]);
        @memcpy(self.text[0..@min(info.message.len, self.text.len)], info.message[0..@min(info.message.len, self.text.len)]);
    }
};

fn reportOf(realm: runtime.Context, source: []const u8) !Report {
    var report: Report = .{};
    const got = engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "https://node650.test/a.js", null, testing.allocator, .{ .report = Report.note, .host = &report }) catch return report;
    testing.allocator.free(got);
    return report;
}

test "node650: an exception that a member threw and nobody caught is reported from where it was thrown" {
    var page = try Page.make();
    defer page.end();
    // `limit` first, in the same line: V8's own message for the same source stands beside each.
    const sources = [_][]const u8{
        "\n\n  document.createElement('1');",
        "\n  { const f = () => {\n    document.querySelector('::'); };\n  f(); }",
        "\n  try { document.createElement('1'); }\n  finally { globalThis.x = 1; }",
        "\n  try {\n document.createElement('1'); } catch (e) {\n       throw e; }",
        "\n  ({ get y() {\n   return document.body.appendChild(null); } }).y;",
        "\n  [1].forEach(() => {\n     document.createTreeWalker(); });",
        "\n  document.createTreeWalker(document, 1, () => {\n   document.createElement('1'); }).nextNode();",
        "\n  new (class { constructor() {\n    document.createAttribute(''); } })();",
        "\n  eval('\\n document.createElement(\"1\")');",
    };
    for (sources) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        var buffer: [512]u8 = undefined;
        const quiet = try reportOf(page.realm, try std.fmt.bufPrint(&buffer, "Error.stackTraceLimit = 10; {s}", .{source}));
        const before = try counter("throws_with_no_message");
        const told = try reportOf(page.realm, try std.fmt.bufPrint(&buffer, "Error.stackTraceLimit = 00; {s}", .{source}));
        try testing.expectEqual(before, try counter("throws_with_no_message"));
        errdefer std.debug.print("{s}:{d}:{d}, and by V8's message {s}:{d}:{d}\n", .{ quiet.file, quiet.line, quiet.column, told.file, told.line, told.column });
        try testing.expectEqual(@as(usize, 1), told.count);
        try testing.expect(told.line > 1 and told.column > 0);
        try testing.expectEqualDeep(told, quiet);
    }
    try testing.expect(try counter("throws_with_no_message") > 0);
}

const Client = struct {
    received: std.ArrayListUnmanaged(u8) = .empty,

    fn hear(host: ?*anyopaque, message: []const u8) void {
        const self: *Client = @ptrCast(@alignCast(host.?));
        self.received.appendSlice(testing.allocator, message) catch {};
    }
};

test "node650: a DevTools client that evaluates a call that fails hears where it was thrown" {
    if (engine.capabilities.inspector_protocol == .unsupported) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "let n = 0; try { document.createElement('1'); } catch { n = 1; } n === 1 ? 'ok' : 'no'");
    var client: Client = .{};
    defer client.received.deinit(testing.allocator);
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &client, .send = Client.hear });
    defer engine.inspectorDisconnect(session);
    _ = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://node650.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    for ([_][2][]const u8{
        .{ "document.createElement('1')", "InvalidCharacterError" },
        .{ "document.body.appendChild(null)", "TypeError" },
    }) |call| {
        errdefer std.debug.print("{s}: {s}\n", .{ call[0], client.received.items });
        client.received.clearRetainingCapacity();
        var buffer: [256]u8 = undefined;
        engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"\\n\\n    {s}\"}}}}", .{call[0]}));
        try testing.expect(std.mem.indexOf(u8, client.received.items, call[1]) != null);
        try testing.expect(std.mem.indexOf(u8, client.received.items, "\"lineNumber\":2,\"columnNumber\":") != null);
        try testing.expect(std.mem.indexOf(u8, client.received.items, "\"scriptId\":\"") != null);
        try testing.expect(std.mem.indexOf(u8, client.received.items, "\"columnNumber\":0,") == null);
    }
}

test "node650: a page of a browser that lets DevTools clients in, and one that has a client, have V8 go over their calls once, too" {
    if (engine.capabilities.inspector_protocol == .unsupported) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    // What a Browser does with every agent, whether or not anybody comes.
    engine.installInspectorClient(page.agent, null);
    try catchesWithNoMessage(&page);
    var client: Client = .{};
    defer client.received.deinit(testing.allocator);
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &client, .send = Client.hear });
    defer engine.inspectorDisconnect(session);
    _ = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://node650.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    engine.inspectorDispatch(session, "{\"id\":1,\"method\":\"Runtime.enable\"}");
    try catchesWithNoMessage(&page);
    // What the client evaluates is in V8's own catch, and the page's next call is not.
    const before = try counter("throws_with_no_message");
    engine.inspectorDispatch(session, "{\"id\":2,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"try { document.createElement('1'); } catch { 1 }\"}}");
    try testing.expectEqual(before, try counter("throws_with_no_message"));
    try catchesWithNoMessage(&page);
}
