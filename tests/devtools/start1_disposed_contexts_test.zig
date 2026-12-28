//! A browser context that a client disposes of takes its memory along. Its Browser ended with the command, but the server kept the profile
//! that it had made for it (the cache of its requests, cookies, storage: 2.6 MB for a page of a shop) until the server itself ended, so a
//! client that takes a context for each page it reads, as Puppeteer's and Playwright's users do, had all of them in memory after a hundred.
//!
//! - Guarded: nothing that lives as long as a context is left of one that was disposed of, on any kind of session, one after another or
//!   several at once.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// What a Browser and a profile keep their memory in: one each, counted for the whole process.
const Scope = std.meta.Child(@FieldType(browser_mod.Browser, "scope"));

const pages = [_]events.Page{
    .{ "/shop", "<!doctype html><title>shop</title><link rel=stylesheet href=/shop.css><p id=price>-</p><script src=/shop.js></script>", "" },
    .{ "/shop.css", "p { color: green }", "Content-Type: text/css\r\nCache-Control: max-age=1000\r\n" },
    .{ "/shop.js", "document.getElementById('price').textContent = '244.99'; localStorage.setItem('seen', '1')", "Content-Type: text/javascript\r\nCache-Control: max-age=1000\r\n" },
};

fn expectScopes(count: usize) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("what the disposed contexts kept their memory in")) {
        if (Scope.liveCount() == count) return;
        std.Thread.yield() catch {};
    }
    try testing.expectEqual(count, Scope.liveCount());
}

test "a browser context that was disposed of leaves neither its Browser nor its profile behind" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const at_first = Scope.liveCount();
    for (0..3) |_| {
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const page = try browser.opened("/shop", context);
        try page.run("if (document.getElementById('price').textContent !== '244.99') throw 0");
        try testing.expect(Scope.liveCount() > at_first);
        _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
        try expectScopes(at_first);
    }
    // And of several that stand beside each other, each its own.
    var contexts: [3][]const u8 = undefined;
    for (&contexts) |*context| {
        context.* = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        _ = try browser.opened("/shop", context.*);
    }
    for (contexts) |context| _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    try expectScopes(at_first);
}
