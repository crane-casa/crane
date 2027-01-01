//! What a navigation of a WebDriver session says where no page came of it (10, "post-navigation checks"; GitHub #2555), and a page that asks whether it may be left (16; GitHub #2556).

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;
const webdriver = @import("webdriver");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const pages = [_]Page{
    .{ "/one", "<!doctype html><title>one</title><p>one</p>", "" },
    .{ "/gone", "", "HTTP/1.1 410 Gone\r\n" },
    .{ "/asks", "<!doctype html><title>asks</title><script>onbeforeunload = e => e.preventDefault()</script><input id=i>", "" },
};

test "a navigation of which no page comes is an error that says why, and an answer of a server is a page" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/one");
        // Nobody listens there (any more).
        var gone: LoopbackListener = try .open(.{});
        const port = gone.port();
        gone.close();
        const nobody = try client.format("http://127.0.0.1:{d}/", .{port});
        try expectError(&client, "/url", try client.format("{{\"url\":\"{s}\"}}", .{nobody}), "unknown error", "net::ERR_CONNECTION_REFUSED");
        try client.expect(try client.format("\"{s}\"", .{nobody}), .GET, "/url", "");
        try expectError(&client, "/refresh", "{}", "unknown error", "net::ERR_CONNECTION_REFUSED");
        try client.expect("null", .POST, "/back", "");
        try client.expect("\"one\"", .GET, "/title", "");
        try expectError(&client, "/forward", "{}", "unknown error", "net::ERR_CONNECTION_REFUSED");
        // The next one is asked for itself.
        try client.go("/one");
        try client.go("/gone");
        try client.go("/missing");
        try client.expect("null", .POST, "/refresh", "");
        // Of a file the standard asks nothing.
        try client.expect("null", .POST, "/url", "{\"url\":\"file:///nobody/has/this\"}");
        // A frame that has no page is the page's matter.
        try client.go("/one");
        _ = try client.run(try client.format("document.body.append(Object.assign(document.createElement('iframe'), {{ src: '{s}' }}))", .{nobody}));
        try client.expect("null", .POST, "/refresh", "");
    }
}

test "a page is left without a question, whatever the session's capabilities say of the prompt for that" {
    for ([_][]const u8{ "accept", "dismiss", "dismiss and notify", "ignore" }) |handler| {
        errdefer std.debug.print("{s}\n", .{handler});
        var client: Client = undefined;
        const wanted = try std.fmt.allocPrint(testing.allocator, "{{\"unhandledPromptBehavior\":{{\"beforeUnload\":\"{s}\"}}}}", .{handler});
        defer testing.allocator.free(wanted);
        try client.startWith(.threads, &pages, wanted);
        defer client.stop();
        try client.go("/asks");
        _ = try client.say(.POST, try client.format("/element/{s}/value", .{try client.find("#i")}), "{\"text\":\"typed\"}");
        try client.go("/one");
        try client.expect("\"one\"", .GET, "/title", "");
        try client.expect("no such alert", .GET, "/alert/text", "");
    }
}

test "the server takes certificates that its sessions trust beside the system's" {
    try testing.expectEqualStrings("/certs/mine.pem", webdriver.Config.parse(&.{ "--ca-bundle=/certs/mine.pem", "--port", "4444" }).run.ca_bundle.?);
    try testing.expectEqual(null, webdriver.Config.parse(&.{}).run.ca_bundle);
}

fn expectError(client: *Client, path: []const u8, body: []const u8, what: []const u8, why: []const u8) !void {
    errdefer std.debug.print("{s} {s}\n", .{ path, body });
    const answer = try client.ask(.POST, try client.format("/session/{s}{s}", .{ client.id, path }), body);
    const value = answer.object.get("value").?;
    if (value != .object) return error.NoError;
    try testing.expectEqualStrings(what, value.object.get("error").?.string);
    try testing.expectEqualStrings(why, value.object.get("message").?.string);
}
