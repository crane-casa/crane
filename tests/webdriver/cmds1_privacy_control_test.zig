//! WebDriver's two commands of Global Privacy Control (specs/w3c/gpc.md, 8; GitHub #2183): what the session's person asks, of each page that
//! is opened from then on. Chrome 160 and Firefox 162 pass webdriver/tests/classic/external/global_privacy_control/; Safari was not asked.

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/one", "<!doctype html><title>one</title>", "" },
    .{ "/two", "<!doctype html><title>two</title>", "" },
};

const member = "return navigator.globalPrivacyControl";

test "Set and Get Global Privacy Control: for every window of the session, from its next page on" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        // (A new session is one that nobody has asked anything of.)
        try client.expect("{\"gpc\":false}", .GET, "/privacy", "");
        try client.go("/one");
        try client.expect("{\"gpc\":true}", .POST, "/privacy", "{\"gpc\":true}");
        try client.expect("{\"gpc\":true}", .GET, "/privacy", "");
        try client.expectRun("false", member);
        try client.go("/two");
        try client.expectRun("true", member);
        // A window that is opened later.
        const made = try client.say(.POST, "/window/new", "{\"type\":\"tab\"}");
        const value = try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), made, .{});
        try client.expect("null", .POST, "/window", try client.format("{{\"handle\":\"{s}\"}}", .{value.object.get("handle").?.string}));
        try client.go("/one");
        try client.expectRun("true", member);

        // A dialog holds neither up, for no page is asked.
        _ = try client.run("setTimeout(() => alert('there'))");
        try client.expect("{\"gpc\":false}", .POST, "/privacy", "{\"gpc\":false}");
        try client.expect("{\"gpc\":false}", .GET, "/privacy", "");
        for ([_][]const u8{ "{}", "{\"gpc\":null}", "{\"gpc\":1}", "{\"gpc\":\"true\"}", "{\"gpc\":[]}", "{\"gpc\":{}}", "[true]", "" }) |given| {
            try client.expect("invalid argument", .POST, "/privacy", given);
        }
        try client.expect("{\"gpc\":false}", .GET, "/privacy", "");
    }
}
