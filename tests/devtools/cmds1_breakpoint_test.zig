//! A page whose script the debugger has paused, and a client that closes it (GitHub
//! #1265): it closes, as in Chrome for Testing 160.0.8195.19 (wpt-results/lanes/cmds1/
//! evidence/popups/pauseclose-chrome160.txt), and the other pages of its context go on.
//!
//! The close comes below the page's own script then, whoever called that one: a timer, an event, or the script of a page that is not the paused one. What
//! the script returns into needs the page's realm (GitHub #1842).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

test "a client closes a page that stands at a breakpoint, and the pages beside it go on" {
    for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other: Tab = .first(&fx);
        const client: Tab = .browser(&fx);
        try other.go("/other");
        const page = try other.beside("/page");
        _ = try page.ok("Debugger.enable", .{});
        const from = fx.rec.log.items.len;
        _ = try page.tell("Runtime.evaluate", .{ .expression = "debugger; document.title = 'it went on'" });
        _ = try page.hears("Debugger.paused", from, &.{});
        if (method[0] == 'T') {
            _ = try client.ok(method, .{ .targetId = page.target });
        } else _ = try page.tell(method, .{});
        _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        try other.expect("other, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
    }
}

/// What stops `frame`'s script in a callback of its own.
const callbacks = [_][]const u8{
    "setTimeout(() => { debugger; document.title = 'it went on' })",
    "addEventListener('stop', () => { debugger; document.title = 'it went on' }); setTimeout(() => dispatchEvent(new Event('stop')))",
    "Promise.resolve().then(() => { debugger; document.title = 'it went on' })",
};

test "a client closes a page whose callback stands at a breakpoint, its own or a frame's, and the pages beside it go on" {
    for ([_][]const u8{ "", "document.body.append(document.createElement('iframe')); frames[0]." }) |frame| for (callbacks) |callback| {
        errdefer std.debug.print("{s}{s}\n", .{ frame, callback });
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other: Tab = .first(&fx);
        try other.go("/other");
        const page = try other.beside("/page");
        _ = try page.ok("Debugger.enable", .{});
        const from = fx.rec.log.items.len;
        try page.run(try page.format("{s}eval({f})", .{ frame, std.json.fmt(callback, .{}) }));
        _ = try page.hears("Debugger.paused", from, &.{});
        _ = try page.tell("Page.close", .{});
        _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        try other.expect("other, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
    };
}

test "a client closes a page whose callback has called a script of another page, which stands at a breakpoint" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const client: Tab = .browser(&fx);
    const page = try Tab.first(&fx).beside("/page");
    _ = try page.ok("Runtime.evaluate", .{ .expression = "opened = open('/other')", .userGesture = true });
    const popup = try page.popup("/other");
    try popup.expect("complete", "new Promise(done => document.readyState === 'complete' ? done('complete') : addEventListener('load', () => done('complete')))");
    _ = try popup.ok("Debugger.enable", .{});
    try popup.run("function stop() { debugger; document.title = 'it went on' }");
    const from = fx.rec.log.items.len;
    try page.run("setTimeout(() => opened.stop())");
    _ = try popup.hears("Debugger.paused", from, &.{});
    _ = try page.tell("Page.close", .{});
    // The client hears it at once: the other page is still paused.
    _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
    try testing.expect(fx.rec.eventIndex("Debugger.resumed", popup.session, from, &.{}) == null);
    _ = try popup.ok("Debugger.resume", .{});
    try popup.expect("it went on, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");
}
