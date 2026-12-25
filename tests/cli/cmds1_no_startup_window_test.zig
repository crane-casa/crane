//! crane started with Chrome's --no-startup-window has no page of its own (GitHub #1307): Playwright gives it always, and counts the
//! pages that it finds in the browser. A client makes the first one, and the browser stays without any.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const crane = @import("crane");
const browser = @import("browser");

/// How many tabs the Browser has, counted on its thread.
fn tabCount(host: *browser.BrowserHost) !usize {
    const Count = struct {
        count: ?usize = null,
        fn run(context: ?*anyopaque, b: *browser.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const tabs = b.listTabs(b.allocator) catch return;
            defer browser.Browser.freeTabs(b.allocator, tabs);
            self.count = tabs.len;
        }
    };
    var c: Count = .{};
    try host.call(&c, Count.run);
    return c.count orelse error.ListFailed;
}

test "with --no-startup-window the browser has no page until its client makes one, and stays when that is closed" {
    var bad: []const u8 = "";
    // Playwright's launch, and Puppeteer's, which asks for a window.
    for ([_][]const []const u8{ &.{ "--headless", "--remote-debugging-pipe", "--no-startup-window" }, &.{ "--headless=new", "--remote-debugging-port=0", "about:blank" } }, [_]usize{ 0, 1 }) |args, pages| {
        const options = try crane.parseOptions(args, &bad);
        const host = try browser.BrowserHost.start(testing.allocator, crane.browser_cli.browserConfig(options, null));
        defer host.stop();
        try crane.browser_cli.openFirstWindow(host, options);
        try testing.expectEqual(pages, try tabCount(host));
        const tab = try host.createTab(.{});
        try testing.expectEqual(pages + 1, try tabCount(host));
        const said = try host.evaluate(testing.allocator, tab, "document.title = 'made'; document.title", .{}, give_up.hostCall(give_up.default_ms));
        defer said.deinit(testing.allocator);
        try testing.expectEqualStrings("{\"type\":\"string\",\"value\":\"made\"}", said.json);
        try host.closeTab(tab, .{});
        try testing.expectEqual(pages, try tabCount(host));
        try testing.expect(try host.createTab(.{}) != tab);
    }
}
