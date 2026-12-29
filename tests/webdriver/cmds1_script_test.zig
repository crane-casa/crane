//! What a script of a WebDriver client may be, and what it may give back (GitHub #2082).

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{.{ "/page", "<!doctype html><title>page</title><input type=file id=file multiple><p id=p class='a b'>text", "" }};

/// `script` in Execute Async Script.
fn expectAsync(client: *Client, expected: []const u8, script: []const u8) !void {
    try client.expect(expected, .POST, "/execute/async", try client.format("{{\"script\":{f},\"args\":[]}}", .{std.json.fmt(script, .{})}));
}

test "a script that does not parse is an error with the engine's words" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][]const u8{ "/execute/sync", "/execute/async" }) |way| for ([_][2][]const u8{
        .{ "return (", "SyntaxError: Unexpected token '}'" },
        .{ "let a = 1; let a = 2", "SyntaxError: Identifier 'a' has already been declared" },
        .{ "await (", "SyntaxError: Unexpected token '}'" },
    }) |one| {
        errdefer std.debug.print("{s} {s}\n", .{ way, one[0] });
        const answer = try client.ask(.POST, try client.format("/session/{s}{s}", .{ client.id, way }), try client.format("{{\"script\":{f},\"args\":[]}}", .{std.json.fmt(one[0], .{})}));
        const value = answer.object.get("value").?;
        try testing.expectEqualStrings("{\"error\":\"javascript error\"", (try std.json.Stringify.valueAlloc(client.arena.allocator(), value, .{}))[0..27]);
        try testing.expectEqualStrings(one[1], value.object.get("message").?.string);
    };
    // The page's own error events have nothing of it.
    try client.expectRun("0", "window.errors = 0; addEventListener('error', () => errors++); return errors");
    try client.expect("javascript error", .POST, "/execute/sync", "{\"script\":\"return (\",\"args\":[]}");
    try client.expectRun("0", "return errors");
}

test "a script may await" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][2][]const u8{
        .{ "\"b\"", "let a = await Promise.resolve('b'); return a" },
        .{ "[1,\"page\"]", "const one = await new Promise(done => setTimeout(done, 1, 1)); return [one, this.document.title]" },
        // The parenthesis would make it a call of a function `await` where nothing awaits.
        .{ "3", "return await (1 + 2)" },
        .{ "javascript error", "await Promise.reject(new Error('no'))" },
        // No keyword but where it awaits.
        .{ "\"await\"", "return 'await'" },
        .{ "4", "var await = 4; return await" },
    }) |one| try client.expectRun(one[0], one[1]);
    for ([_][2][]const u8{
        .{ "\"b\"", "arguments[0](await Promise.resolve('b'))" },
        // Its end is not the result: the callback is called later.
        .{ "\"later\"", "await null; setTimeout(arguments[0], 1, 'later')" },
        .{ "\"its own\"", "await null; return 'its own'" },
        .{ "javascript error", "await null; throw new Error('no')" },
        .{ "null", "return Promise.resolve()" },
    }) |one| try expectAsync(&client, one[0], one[1]);
}

test "an object that a script returns has what its prototypes give it, and is what its toJSON says" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][2][]const u8{
        .{ "{\"x\":1,\"y\":2,\"width\":3,\"height\":4,\"top\":2,\"right\":4,\"bottom\":6,\"left\":1}", "return new DOMRect(1, 2, 3, 4)" },
        .{ "{\"own\":2,\"inherited\":1}", "return Object.create({ inherited: 1 }, { own: { value: 2, enumerable: true }, hidden: { value: 3 } })" },
        .{ "\"1970-01-01T00:00:00.000Z\"", "return new Date(0)" },
        .{ "\"http://a.test/\"", "return new URL('http://a.test')" },
        .{ "[\"its own\"]", "return Object.assign(new Date(0), { toJSON: () => ['its own'] })" },
        .{ "{\"a\":1}", "return new (class { a = 1; get b() { return 2 } })" },
        .{ "{\"toJSON\":1}", "return { toJSON: 1 }" },
        .{ "[true,true]", "return [screen.width > 0, performance.timing.fetchStart > 0]" },
        // Each leads to every other one of the page.
        .{ "[{},{}]", "return [document.getElementById('p').firstChild, document.getElementById('p').attributes[0]]" },
        // What is in it once more, by its prototype or itself, has no end; and what a member throws is the client's to know.
        .{ "javascript error", "const a = Object.create({}); Object.getPrototypeOf(a).again = a; return a" },
        .{ "javascript error", "return Object.create({ get b() { throw new Error('no') } , c: 1 })" },
        // No function of the page's own is asked which members there are.
        .{ "{\"b\":2,\"a\":1}", "Object.keys = Object.getOwnPropertyNames = Reflect.ownKeys = () => ['wrong']; Array.prototype[Symbol.iterator] = Array.prototype.push = null; return Object.create({ a: 1 }, { b: { value: 2, enumerable: true } })" },
    }) |one| try client.expectRun(one[0], one[1]);
    for ([_][2][]const u8{ .{ "screen", "width" }, .{ "performance.timing", "fetchStart" }, .{ "performance.getEntriesByType('navigation')[0]", "domComplete" }, .{ "document", "location" } }) |one| {
        errdefer std.debug.print("{s}\n", .{one[0]});
        const value = try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), try client.run(try client.format("return {s}", .{one[0]})), .{});
        try testing.expect(value.object.contains(one[1]));
    }
}

test "a collection that a script returns is a list" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/page");
    for ([_][2][]const u8{
        .{ "[\"a\",[\"b\"]]", "return (function () { return arguments })('a', ['b'])" },
        .{ "[\"a\"]", "return (function () { 'use strict'; return arguments })('a')" },
        .{ "[]", "return (function () { return arguments })()" },
        .{ "[\"a\",\"b\"]", "return document.getElementById('p').classList" },
        .{ "{\"0\":\"a\",\"length\":1}", "return { 0: 'a', length: 1 }" },
        .{ "{\"length\":1,\"callee\":2}", "return { length: 1, callee: 2 }" },
        .{ "{\"0\":7}", "return new Uint8Array([7])" },
        .{ "true", "return document.all.length > 5" },
    }) |one| try client.expectRun(one[0], one[1]);
    // As many as there are, each the element that it is.
    const all = try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), try client.run("return document.all"), .{});
    const count = try std.fmt.parseInt(usize, try client.run("return document.all.length"), 10);
    try testing.expectEqual(count, all.array.items.len);
}
