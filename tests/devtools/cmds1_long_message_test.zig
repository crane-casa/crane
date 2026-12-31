//! A long message of a client's says what a short one does, and is refused as one, whoever has it to answer: the page, its inspector, or the browser
//! (GitHub #2329; src/devtools/large_message.zig, whose own tests count what it takes).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const long = @import("devtools").large_message.more_than;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title>", "" }};

/// `one`, so many times that it makes a message long.
fn many(arena: std.mem.Allocator, one: []const u8) ![]const u8 {
    const text = try arena.alloc(u8, 2 * long / one.len * one.len);
    for (text, 0..) |*byte, i| byte.* = one[i % one.len];
    return text;
}

const Cookie = struct {
    name: []const u8,
    value: []const u8,
    url: []const u8 = "https://a.test/",
    secure: bool = true,
    httpOnly: bool = true,
    sameSite: []const u8 = "None",
    expires: f64 = 4e9,
    sourcePort: i64 = 443,
    partitionKey: struct { topLevelSite: []const u8 = "https://b.test", hasCrossSiteAncestor: bool = false } = .{},
};

test "a command in a long message does what it says, and one that it does not take is refused" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const page = try Tab.first(&fx).opened("/page", null);
    const arena = fx.arena_state.allocator();
    // The page's.
    const html = try many(arena, "\u{e9}<b>\"\n</b>");
    _ = try page.ok("Page.setDocumentContent", .{ .frameId = page.target, .html = html });
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{d}", .{html.len / "\u{e9}<b>\"\n</b>".len}), try page.says("String(document.body.textContent.split('\u{e9}\"\\n').length - 1)"));
    // Its inspector's.
    const text = try many(arena, "ab");
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{d}", .{text.len}), try page.says(try std.fmt.allocPrint(arena, "String('{s}'.length)", .{text})));
    // The browser's: cookies, with each member that one has.
    const cookies = try arena.alloc(Cookie, 40);
    for (cookies, 0..) |*cookie, i| cookie.* = .{ .name = try std.fmt.allocPrint(arena, "n{d}", .{i}), .value = text[0..3000] };
    _ = try browser.ok("Storage.setCookies", .{ .cookies = cookies });
    const kept = cdp.at(try browser.ok("Storage.getCookies", .{}), "cookies").?.array.items;
    try testing.expectEqual(cookies.len, kept.len);
    try testing.expectEqualStrings("https://b.test", cdp.stringAt(kept[0], "partitionKey.topLevelSite").?);
    // What none of them takes, and what it does not name.
    const ones = try arena.alloc(i64, long);
    @memset(ones, 1);
    for ([_]Tab{ page, browser }) |tab| try tab.refused("Storage.setCookies", .{ .cookies = ones }, -32602, "Invalid parameters");
    try page.refused("Fetch.enable", .{ .patterns = ones }, -32602, "Invalid parameters");
    try browser.refused("Target.setAutoAttach", .{ .autoAttach = ones, .waitForDebuggerOnStart = false }, -32602, "Invalid parameters");
    _ = try page.ok("DOM.getDocument", .{ .ones = ones, .depth = 1 });
    _ = try browser.ok("Browser.getVersion", .{ .ones = ones });
    try page.refused("No.such", .{ .ones = ones }, -32601, "'No.such' wasn't found");
}
