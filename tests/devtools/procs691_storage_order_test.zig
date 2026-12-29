//! What a page has written to localStorage before it answers a client is there for that client in the next page, whichever thread or process
//! has it (GitHub #691, #2204): the change is one task of that page's thread and the client's command another, and the command may get there
//! first. In both forms: a page's copy of its site's storage is its own in each.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{ .{ "/one", "<!doctype html><title>one</title>", "" }, .{ "/two", "<!doctype html><title>two</title>", "" }, .{ "/still", "still", "" } };

test "a client that hears what one page has written finds it in the next, though its command comes to that page ahead of the page's own tasks" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const one: Tab = .first(&fx);
    try one.go("/one");
    const two = try one.opened("/two", null);
    try one.expect("before", "localStorage.mark = 'before'");
    try two.expect("before", "localStorage.mark");
    // The second page stands in a request. A navigation goes ahead of what its thread has to do then, with every command that came before it: the
    // turn that each of those had is there for the next one.
    fx.site.hold("/still");
    _ = try two.begin("(() => { const x = new XMLHttpRequest(); x.open('GET', '/still', false); x.send(); })()");
    try testing.expect(fx.site.awaitHeld());
    _ = try two.begin("'asked'");
    _ = try two.tell("Page.navigate", .{ .url = try two.format("{s}/two#there", .{fx.origin}) });
    try one.expect("now", "localStorage.mark = 'now'");
    const reads = try two.begin("localStorage.mark");
    // (The browser's own answer: what was said before it is on its way to the page, and the request's answer comes behind that.)
    _ = try Tab.browser(&fx).ok("Browser.getVersion", .{});
    fx.site.letGo();
    try testing.expectEqualStrings("now", try two.end(reads));
}

test "a page that stands at a breakpoint has what another page has written meanwhile, for the client that asks it there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const one: Tab = .first(&fx);
    try one.go("/one");
    const two = try one.opened("/two", null);
    try one.expect("before", "localStorage.mark = 'before'");
    try two.expect("before", "localStorage.mark");
    _ = try two.ok("Debugger.enable", .{});
    const from = fx.rec.log.items.len;
    const stands = try two.begin("(() => { const then = localStorage.mark; debugger; return then + ', ' + localStorage.mark; })()");
    _ = try two.hears("Debugger.paused", from, &.{});
    try one.expect("now", "localStorage.mark = 'now'");
    // (No promise: none is settled while the page stands there.)
    const reads = try two.ok("Runtime.evaluate", .{ .expression = "localStorage.mark", .returnByValue = true });
    try testing.expectEqualStrings("now", cdp.stringAt(reads, "result.value").?);
    _ = try two.ok("Debugger.resume", .{});
    try testing.expectEqualStrings("before, now", try two.end(stands));
}
