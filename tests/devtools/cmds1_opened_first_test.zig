//! A client that hears what a page says after `window.open()` has heard of the page that it opened (GitHub #2137): it asks for that one as soon
//! as the other's dialog is there. A page's events go to the client from the page's thread, and those of the targets from the server's, which
//! hears of the new tab by a message. As in Chrome 160, whose browser process makes the target while `window.open()` waits for it, and as
//! Firefox 162 tells it over WebDriver BiDi. (Safari has neither protocol.)

const std = @import("std");
const testing = std.testing;
const devtools = @import("devtools");
const give_up = @import("give_up");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{ .{ "/first", "<!doctype html><title>first</title>", "" }, .{ "/when", "", "" }, .{ "/said", "", "" } };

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

test "a client hears of a page that another one opens before what the other one says next" {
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
    const browser: Tab = .browser(&fx);
    const other = try page.another();
    try page.go("/first");
    for ([_]Tab{ page, other }) |who| _ = try who.ok("Runtime.enable", .{});
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    _ = try browser.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    fx.site.hold("/when");
    _ = try page.says("(fetch('/when').then(() => { open('about:blank'); console.log('behind it'); navigator.sendBeacon('/said') }), 1)");
    try testing.expect(fx.site.awaitHeld());
    const from = fx.rec.log.items.len;
    // The page opens the other one, and has said something behind that, while the server's thread stands.
    var held: Held = .{};
    try testing.expect(fx.server.postTask(Held.Task, .{ .held = &held }));
    try Held.waitFor(&held.entered);
    fx.site.letGo();
    const has_said = fx.site.awaitAsked("/said");
    held.goes_on.store(true, .release);
    try testing.expect(has_said);
    for ([_]Tab{ page, other }) |who| {
        const said = try who.hears("Runtime.consoleAPICalled", from, &.{});
        for ([_][]const u8{ "Target.targetCreated", "Target.attachedToTarget" }) |told| {
            const at = fx.rec.eventIndex(told, "", from, &.{.{ .path = "params.targetInfo.type", .equals = "page" }}) orelse return error.NotToldYet;
            errdefer std.debug.print("at {d}: {s}, {d}: Runtime.consoleAPICalled\n", .{ at, told, said });
            try testing.expect(at < said);
        }
    }
}
