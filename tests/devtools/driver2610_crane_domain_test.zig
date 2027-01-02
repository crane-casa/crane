//! Crane's own domain of the DevTools protocol (docs/devtools.md; GitHub #2610): a WebDriver server that is a program of its own says the commands of
//! its sessions with `Crane.webDriverCommand`, and hears after `Crane.enable` what Chrome's protocol has no word for. Any client may, over a port as
//! over a pipe. What the MCP server asks for itself stays between the two.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>its title</title><p id=a>first</p>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

fn began(fx: *events.Fixture, in_processes: bool) !void {
    fx.* = .{ .own_processes = in_processes };
    try fx.start(.{}, &pages);
}

/// WebDriver's success data of `command`.
fn driven(tab: Tab, params: anytype) ![]const u8 {
    return tab.format("{f}", .{std.json.fmt(cdp.at(try tab.ok("Crane.webDriverCommand", params), "value").?, .{})});
}

test "a client has a command of WebDriver's done in a page, and hears WebDriver's own error" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = undefined;
        try began(&fx, in_processes);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        try testing.expectEqualStrings("\"its title\"", try driven(page, .{ .command = "get_title" }));
        const found = try page.ok("Crane.webDriverCommand", .{ .command = "find_element", .parameters = .{ .using = "css selector", .value = "#a" } });
        const id = cdp.at(found, "value").?.object.values()[0].string;
        try testing.expectEqualStrings("\"first\"", try driven(page, .{ .command = "get_element_text", .id = id }));
        const none = try page.ok("Crane.webDriverCommand", .{ .command = "find_element", .parameters = .{ .using = "css selector", .value = "b" } });
        try testing.expectEqualStrings("no_such_element", cdp.stringAt(none, "error").?);
        try page.refused("Crane.webDriverCommand", .{ .command = "no_such_command" }, -32000, "Invalid parameters");
        // A script that it runs is the page's own, and so is the tab that it is in.
        try testing.expectEqualStrings("\"/page\"", try driven(page, .{ .command = "execute_script", .parameters = .{ .script = "return location.pathname", .args = &[_]i32{} } }));
    }
}

test "a client hears that no page comes, and why, once it has enabled the domain" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = undefined;
        try began(&fx, in_processes);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        const from = fx.rec.log.items.len;
        // (Port 1 is one that no page may ask.)
        _ = try page.ask("Page.navigate", .{ .url = "http://127.0.0.1:1/" });
        _ = try page.ok("Crane.enable", .{});
        try testing.expectEqual(null, fx.rec.eventIndex("Crane.navigationFailed", page.session, from, &.{}));
        _ = try page.ask("Page.navigate", .{ .url = "http://127.0.0.1:1/" });
        const heard = fx.rec.at(try page.hears("Crane.navigationFailed", from, &.{}));
        try testing.expectEqualStrings("net::ERR_UNSAFE_PORT", cdp.stringAt(heard, "params.errorText").?);
        try page.go("/page");
        _ = try page.ok("Crane.disable", .{});
        const last = fx.rec.log.items.len;
        _ = try page.ask("Page.navigate", .{ .url = "http://127.0.0.1:1/" });
        _ = try page.ok("Runtime.enable", .{});
        try testing.expectEqual(null, fx.rec.eventIndex("Crane.navigationFailed", page.session, last, &.{}));
    }
}

test "a client hears that a page stands in the dialog of another one, and that it does no more" {
    var fx: events.Fixture = undefined;
    try began(&fx, false);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const other = try page.beside("/other");
    const late = try other.another();
    _ = try page.ok("Page.enable", .{});
    _ = try other.ok("Crane.enable", .{});
    const from = fx.rec.log.items.len;
    const alert = try page.tell("Runtime.evaluate", .{ .expression = "alert('stop')" });
    const held = fx.rec.at(try other.hears("Crane.heldByDialog", from, &.{}));
    try testing.expectEqualStrings(page.target, cdp.stringAt(held, "params.targetId").?);
    // Who enables it meanwhile hears it at once, though the page cannot answer.
    const enabled = try late.tell("Crane.enable", .{});
    _ = try late.hears("Crane.heldByDialog", from, &.{.{ .path = "params.targetId", .equals = page.target }});
    const before_end = fx.rec.log.items.len;
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    _ = try page.answerAt(alert);
    _ = try late.answerAt(enabled);
    for ([_]Tab{ other, late }) |tab| {
        const over = fx.rec.at(try tab.hears("Crane.heldByDialog", before_end, &.{}));
        try testing.expectEqual(null, cdp.stringAt(over, "params.targetId"));
    }
}

test "what only the MCP server asks is not there for a client, whether it has enabled the domain or not" {
    var fx: events.Fixture = undefined;
    try began(&fx, false);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    for (0..2) |_| {
        for ([_][]const u8{ "Crane._craneDumpDocument", "Crane._craneSettle", "Crane._webDriverCommand" }) |method| try page.refused(method, .{}, -32601, try page.format("'{s}' wasn't found", .{method}));
        _ = try page.ok("Crane.enable", .{});
    }
}
