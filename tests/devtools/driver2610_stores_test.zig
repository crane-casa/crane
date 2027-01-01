//! WebDriver's cookie commands and its Set Permission by a client outside (`Crane.webDriverCommand`; GitHub #2610): the browser has the cookies and the
//! permissions, also of a page that is a process of its own, which never hears of what no script may see (src/devtools/webdriver_stores.zig).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>document.cookie = 'seen=by all'</script>", "Set-Cookie: hidden=from script; HttpOnly; Path=/page\r\n" },
};

/// The value of the cookie `name`; null: there is none.
fn cookie(tab: Tab, name: []const u8) !?[]const u8 {
    const said = try tab.ok("Crane.webDriverCommand", .{ .command = "get_named_cookie", .id = name });
    if (cdp.stringAt(said, "error")) |code| {
        try testing.expectEqualStrings("no_such_cookie", code);
        return null;
    }
    return cdp.stringAt(said, "value.value");
}

fn does(tab: Tab, params: anytype) !void {
    const said = try tab.ok("Crane.webDriverCommand", params);
    errdefer std.debug.print("{f}\n", .{std.json.fmt(said, .{})});
    try testing.expect((cdp.at(said, "value") orelse return error.Refused) == .null);
}

test "the cookies of a page, those among them that no script sees, and its permissions" {
    for (events.forms) |in_processes| {
        errdefer std.debug.print("in processes: {}\n", .{in_processes});
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        try testing.expectEqualStrings("from script", try cookie(page, "hidden") orelse return error.NoCookie);
        try testing.expectEqualStrings("by all", try cookie(page, "seen") orelse return error.NoCookie);
        try testing.expectEqual(null, try cookie(page, "none"));
        const all = try page.ok("Crane.webDriverCommand", .{ .command = "get_all_cookies" });
        try testing.expectEqual(2, cdp.at(all, "value").?.array.items.len);
        // The page has heard of a change once the command is answered.
        try does(page, .{ .command = "add_cookie", .parameters = .{ .cookie = .{ .name = "given", .value = "by a client" } } });
        try page.expect("true", "document.cookie.includes('given=by a client') && !document.cookie.includes('hidden')");
        try does(page, .{ .command = "delete_cookie", .id = "seen" });
        try page.expect("given=by a client", "document.cookie");
        try does(page, .{ .command = "delete_all_cookies" });
        try page.expect("", "document.cookie");
        try testing.expectEqual(null, try cookie(page, "hidden"));
        const refused = try page.ok("Crane.webDriverCommand", .{ .command = "add_cookie", .parameters = .{ .cookie = .{ .name = "a", .value = "b", .domain = "other.test" } } });
        try testing.expectEqualStrings("invalid_cookie_domain", cdp.stringAt(refused, "error").?);
        // Two commands at once have each its own answer.
        const first = try page.tell("Crane.webDriverCommand", .{ .command = "get_all_cookies" });
        const second = try page.tell("Crane.webDriverCommand", .{ .command = "get_title" });
        try testing.expectEqual(0, cdp.at(fx.rec.at(try page.answerAt(first)), "result.value").?.array.items.len);
        try testing.expectEqualStrings("page", cdp.stringAt(fx.rec.at(try page.answerAt(second)), "result.value").?);
        for ([_][]const u8{ "denied", "granted" }) |state| {
            try does(page, .{ .command = "set_permission", .parameters = .{ .descriptor = .{ .name = "geolocation" }, .state = state } });
            try page.expect(state, "navigator.permissions.query({ name: 'geolocation' }).then(its => its.state)");
        }
    }
}
