//! New Session's capabilities over the HTTP commands (GitHub #1857): a session is as its client asked, or there is none.

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/slow", "<!doctype html><title>slow</title><script>states = [document.readyState]; document.onreadystatechange = () => states.push(document.readyState)</script><img src=/held>", "" },
    .{ "/one", "<!doctype html><title>one</title>", "" },
};

/// The answer to `POST /session` with `body`: the error's code, or that there is a session.
fn newSession(client: *Client, body: []const u8) ![]const u8 {
    const value = (try client.ask(.POST, "/session", body)).object.get("value").?.object;
    const id = value.get("sessionId") orelse return value.get("error").?.string;
    _ = try client.ask(.DELETE, try client.format("/session/{s}", .{id.string}), "");
    return "a session";
}

test "a session says what it is, and has the timeouts that were asked for" {
    var client: Client = undefined;
    try client.startWith(.threads, &pages, "{\"timeouts\":{\"script\":1000,\"implicit\":null},\"acceptInsecureCerts\":true,\"moz:firefoxOptions\":{}}");
    defer client.stop();
    const its = client.capabilities.object;
    try testing.expectEqualStrings("crane", its.get("browserName").?.string);
    for ([_][]const u8{ "browserVersion", "platformName", "userAgent" }) |name| try testing.expect(its.get(name).?.string.len != 0);
    try testing.expect(its.get("acceptInsecureCerts").?.bool and !its.get("strictFileInteractability").?.bool);
    try testing.expectEqualStrings("dismiss and notify", its.get("unhandledPromptBehavior").?.string);
    try testing.expectEqual(1000, its.get("timeouts").?.object.get("script").?.integer);
    try testing.expectEqual(.null, std.meta.activeTag(its.get("timeouts").?.object.get("implicit").?));
    // (The client of these tests sets the first two for itself.)
    try client.expect("null", .POST, "/timeouts", "{\"implicit\":7,\"unknown\":true}");
    const now = try client.say(.GET, "/timeouts", "");
    try testing.expect(std.mem.indexOf(u8, now, "\"implicit\":7") != null);
    for ([_][]const u8{ "{\"script\":-1}", "{\"script\":\"1\"}", "{\"pageLoad\":2.5}", "[]", "" }) |body| try client.expect("invalid argument", .POST, "/timeouts", body);
    try client.expect(now, .GET, "/timeouts", "");
    try client.expect("null", .POST, "/timeouts", "{\"script\":null}");
    try testing.expect(std.mem.indexOf(u8, try client.say(.GET, "/timeouts", ""), "\"script\":null") != null);
}

test "what cannot be had makes no session" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    for ([_][2][]const u8{
        .{ "a session", "{\"capabilities\":{}}" },
        .{ "a session", "{\"capabilities\":{\"alwaysMatch\":{\"browserName\":\"crane\"},\"firstMatch\":[{\"platformName\":\"none\"},{}]}}" },
        .{ "session not created", "{\"capabilities\":{\"alwaysMatch\":{\"browserName\":\"chrome\"}}}" },
        .{ "session not created", "{\"capabilities\":{\"alwaysMatch\":{\"proxy\":{\"proxyType\":\"pac\",\"proxyAutoconfigUrl\":\"http://a/\"}}}}" },
        .{ "invalid argument", "{\"capabilities\":{\"alwaysMatch\":{\"pageLoadStrategy\":\"fast\"}}}" },
        .{ "invalid argument", "{\"capabilities\":{\"firstMatch\":[]}}" },
        .{ "invalid argument", "{}" },
        .{ "invalid argument", "" },
    }) |its| {
        errdefer std.debug.print("{s}\n", .{its[1]});
        try testing.expectEqualStrings(its[0], try newSession(&client, its[1]));
    }
}

test "a prompt that nobody handles goes as the session has it" {
    for ([_][4][]const u8{
        // The behaviour, what Get Title says beside an open prompt() with a default text, what became of it, and whether it is open.
        .{ "\"dismiss and notify\"", "unexpected alert open", "\"null\"", "no such alert" },
        .{ "\"dismiss\"", "\"one\"", "\"null\"", "no such alert" },
        .{ "\"accept and notify\"", "unexpected alert open", "\"text\"", "no such alert" },
        .{ "\"accept\"", "\"one\"", "\"text\"", "no such alert" },
        .{ "\"ignore\"", "unexpected alert open", "", "\"why?\"" },
        .{ "{\"default\":\"accept\",\"prompt\":\"dismiss\"}", "\"one\"", "\"null\"", "no such alert" },
        .{ "{\"alert\":\"accept\"}", "unexpected alert open", "\"null\"", "no such alert" },
    }) |its| {
        errdefer std.debug.print("{s}\n", .{its[0]});
        const always = try std.fmt.allocPrint(testing.allocator, "{{\"unhandledPromptBehavior\":{s}}}", .{its[0]});
        defer testing.allocator.free(always);
        var client: Client = undefined;
        try client.startWith(.threads, &pages, always);
        defer client.stop();
        try client.go("/one");
        try client.expectRun("null", "window.name = String(prompt('why?', 'text'))");
        const answer = (try client.ask(.GET, try client.format("/session/{s}/title", .{client.id}), "")).object.get("value").?;
        if (answer == .object) {
            try testing.expectEqualStrings(its[1], answer.object.get("error").?.string);
            try testing.expectEqualStrings("why?", answer.object.get("data").?.object.get("text").?.string);
        } else try testing.expectEqualStrings(its[1], try client.format("\"{s}\"", .{answer.string}));
        try client.expect(its[3], .GET, "/alert/text", "");
        if (its[2].len != 0) try client.expectRun(its[2], "return window.name");
    }
}

test "a session waits for as much of a page as its strategy says" {
    for ([_][2][]const u8{ .{ "eager", "[\"loading\",\"interactive\"]" }, .{ "none", "" } }) |its| {
        errdefer std.debug.print("{s}\n", .{its[0]});
        var client: Client = undefined;
        try client.startWith(.threads, &pages, if (std.mem.eql(u8, its[0], "eager")) "{\"pageLoadStrategy\":\"eager\"}" else "{\"pageLoadStrategy\":\"none\"}");
        defer client.stop();
        // Its picture has no answer before the session's end.
        try client.go("/slow");
        if (its[1].len != 0) try client.expectRun(its[1], "return states");
        client.site.release();
    }
}
