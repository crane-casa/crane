//! A client makes a page crash, to see what it does then itself (GitHub #1308, #1966): with `Page.crash`, or by sending the page to `chrome://crash`
//! or `chrome://kill`, as Playwright's, Puppeteer's and Selenium's own tests do. What becomes of the page is what becomes of one that crashes by
//! itself, and nothing else goes with it.
//!
//! The words and the numbers are Chrome 160.0.8195.19's, asked on December 28, 2026: it ends the page's process by SIGTRAP for the command, by SIGSEGV
//! and by SIGTERM for the two addresses. Firefox has `about:crashcontent` for it and no such command, Safari neither.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=\"/frame\"></iframe>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/frame", "<!doctype html><title>frame</title>", "" },
    .{ "/began", "", "" },
};

const Way = struct {
    /// Where the page is sent; null: `Page.crash`.
    address: ?[]const u8,
    is_the_frames: bool = false,
    status: []const u8 = "crashed",
    code: i64,

    fn ask(self: Way, page: Tab) !i64 {
        const address = self.address orelse return page.tell("Page.crash", .{});
        const frame: ?[]const u8 = if (self.is_the_frames) cdp.stringAt(cdp.at(try page.ok("Page.getFrameTree", .{}), "frameTree.childFrames").?.array.items[0], "frame.id") else null;
        return page.tell("Page.navigate", .{ .url = address, .frameId = frame });
    }

    /// The browser's own session hears how `target` went.
    fn expectTold(self: Way, fx: *events.Fixture, target: []const u8, from: usize) !void {
        const told = fx.rec.at(try Tab.browser(fx).hears("Target.targetCrashed", from, &.{.{ .path = "params.targetId", .equals = target }}));
        try testing.expectEqualStrings(self.status, cdp.stringAt(told, "params.status").?);
        try testing.expectEqual(self.code, cdp.at(told, "params.errorCode").?.integer);
    }
};

const ways = [_]Way{
    .{ .address = null, .code = 5 },
    .{ .address = "chrome://crash", .code = 11 },
    .{ .address = "chrome://crash/?now#here", .is_the_frames = true, .code = 11 },
    .{ .address = "chrome://kill/", .status = "killed", .code = 15 },
};

test "a page that a client makes crash is told as crashed, takes no other along, and is loaded again" {
    for (ways) |way| {
        errdefer std.debug.print("{s}\n", .{way.address orelse "Page.crash"});
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        const page: Tab = .first(&fx);
        try page.go("/page");
        // (In one process the pages of one browser context may be one Browser's, which goes as a whole.)
        const other = try page.opened("/other", cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });

        const from = fx.rec.log.items.len;
        const asked = try way.ask(page);
        const crashed = try page.hears("Inspector.targetCrashed", from, &.{});
        try way.expectTold(&fx, page.target, from);
        if (way.address == null) {
            // The command itself is never answered, as in Chrome, where nobody is left who could.
            try testing.expectEqual(null, fx.rec.responseIndex(asked));
        } else {
            const answer = fx.rec.responseIndex(asked) orelse return error.NeverAnswered;
            try testing.expect(answer < crashed);
            try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(fx.rec.at(answer), "result.errorText") orelse "");
        }
        try other.expect("other", "document.title");
        try page.refused("Page.crash", .{}, -32000, "The target has already crashed");

        const again = fx.rec.log.items.len;
        try page.goOn("/page");
        _ = try page.hears("Inspector.targetReloadedAfterCrash", again, &.{});
        try page.expect("page", "document.title");
        try testing.expectEqual(null, fx.rec.eventIndex("Inspector.targetCrashed", other.session, 0, &.{}));
    }
}

test "a page whose script never ends crashes at its client's word" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
    const from = fx.rec.log.items.len;
    const hung = try page.tell("Runtime.evaluate", .{ .expression = "const began = new XMLHttpRequest(); began.open('GET', '/began', false); began.send(); for (;;) (() => 0)();" });
    if (!fx.site.awaitAsked("/began")) return error.TheScriptNeverBegan;
    _ = try ways[0].ask(page);
    try ways[0].expectTold(&fx, page.target, from);
    try testing.expectEqual(null, fx.rec.responseIndex(hung));
    try page.goOn("/page");
    try page.expect("page", "document.title");
}

test "a tab that a client opens at such an address has crashed" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/page");
    const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    const from = fx.rec.log.items.len;
    const made = try browser.ok("Target.createTarget", .{ .url = ways[1].address.?, .browserContextId = context });
    try ways[1].expectTold(&fx, cdp.stringAt(made, "targetId").?, from);
    try page.expect("page", "document.title");
}

test "a page's own script gets nowhere with such an address" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    for ([_][]const u8{ "location.href = 'chrome://crash'", "location.replace('chrome://kill')", "window.open('chrome://crash')", "document.querySelector('iframe').src = 'chrome://crash'", "document.body.append(Object.assign(document.createElement('iframe'), { src: 'chrome://crash' }))" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        try page.run(script);
        // (Whatever came of it has come by the time that the page has loaded something else.)
        try page.expect("other", "fetch('/other').then(() => new Promise((done) => setTimeout(done))).then(() => 'other')");
    }
    try page.expect("page", "document.title");
}
