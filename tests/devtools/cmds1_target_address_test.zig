//! A client that has heard of a page's load event has heard of its target's new address too (GitHub #1757): it reads `page.target().url()` as
//! soon as `goto()` is done. The page's events go to it from the page's thread, and those of the target from the server's, which hears of the
//! navigation by a message. As in Chrome 160: Page.frameNavigated, Target.targetInfoChanged, and then what comes of the new page. Firefox and
//! Safari have not these events.

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/first", "<!doctype html><title>first</title>", "" },
    .{ "/when", "", "" },
    .{ "/page", "<!doctype html><title>page</title><script>onload = () => setTimeout(() => navigator.sendBeacon('/loaded'))</script>", "" },
};

/// The server's thread, which takes nothing in until the test lets it.
const Held = struct {
    entered: std.atomic.Value(bool) = .init(false),
    goes_on: std.atomic.Value(bool) = .init(false),

    const Task = struct {
        held: *Held,

        pub fn run(self: *Task, _: *devtools.Server) void {
            self.held.entered.store(true, .release);
            waitFor(&self.held.goes_on) catch {};
        }
    };

    fn waitFor(flag: *const std.atomic.Value(bool)) !void {
        const waiting: give_up.Deadline = .default();
        while (!flag.load(.acquire)) {
            try waiting.check("the server's thread");
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }
};

test "a client hears of the target's new address before anything of the page behind Page.frameNavigated" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try hearsInOrder(pages_in);
    }
}

fn hearsInOrder(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const other = try page.another();
    _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
    try page.go("/first");
    _ = try other.ok("Page.enable", .{});
    fx.site.hold("/when");
    try page.run("fetch('/when').then(() => location.href = '/page')");
    try testing.expect(fx.site.awaitHeld());
    const from = fx.rec.log.items.len;
    // The page loads, and has said so, while the server's thread stands.
    var held: Held = .{};
    try testing.expect(fx.server.postTask(Held.Task, .{ .held = &held }));
    try Held.waitFor(&held.entered);
    fx.site.letGo();
    const has_loaded = fx.site.awaitAsked("/loaded");
    held.goes_on.store(true, .release);
    try testing.expect(has_loaded);
    const url = try page.format("{s}/page", .{fx.origin});
    for ([_]Tab{ page, other }) |who| {
        const over = try who.hears("Page.loadEventFired", from, &.{});
        const there = fx.rec.eventIndex("Page.frameNavigated", who.session, from, &.{.{ .path = "params.frame.url", .equals = url }}) orelse return error.NotThere;
        const told = fx.rec.eventIndex("Target.targetInfoChanged", "", from, &.{.{ .path = "params.targetInfo.url", .equals = url }}) orelse return error.NotToldYet;
        errdefer std.debug.print("at {d}: frameNavigated, {d}: targetInfoChanged, {d}: loadEventFired\n", .{ there, told, over });
        try testing.expect(there < over and told < over);
    }
}
