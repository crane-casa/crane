//! A page whose script the debugger has paused, and a client that closes it (GitHub
//! #1265): it closes, as in Chrome for Testing 160.0.8195.19 (wpt-results/lanes/cmds1/
//! evidence/popups/pauseclose-chrome160.txt), and the other pages of its context go on.
//!
//! The close comes below the page's own script then, whoever called that one: a timer, an event, or the script of a page that is not the paused one. What
//! the script returns into needs the page's realm (GitHub #1842).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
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

/// What stops a page's script in a callback of its own. `went` is there when the script has ended.
const callbacks = [_][]const u8{
    "setTimeout(() => { debugger; went() })",
    "addEventListener('stop', () => { debugger; went() }); setTimeout(() => dispatchEvent(new Event('stop')))",
    "Promise.resolve().then(() => { debugger; went() })",
};
const log = "const say = what => localStorage.said = (localStorage.said ?? '') + what; onpagehide = () => say(' pagehide'); function went() { say('went on, closed ' + closed + ', ' + (document.defaultView === window)) }";

/// The page beside the closed one hears what that one's script did, and goes on.
fn expectSaid(other: Tab, expected: []const u8) !void {
    try other.expect(expected, "new Promise(done => { const look = () => localStorage.said?.endsWith('pagehide') ? done(localStorage.said) : setTimeout(look, 5); look() })");
}

test "a client closes a page whose callback stands at a breakpoint, its own or a frame's, and the pages beside it go on" {
    for ([_]bool{ false, true }) |in_frame| for (callbacks) |callback| {
        errdefer std.debug.print("{s}{s}\n", .{ if (in_frame) "in a frame: " else "", callback });
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other: Tab = .first(&fx);
        try other.go("/other");
        const page = try other.beside("/page");
        try page.run(log);
        _ = try page.ok("Debugger.enable", .{});
        const from = fx.rec.log.items.len;
        const script = try page.format("{f}", .{std.json.fmt(callback, .{})});
        _ = try page.tell("Runtime.evaluate", .{ .expression = try page.format("{s}eval({s})", .{ if (in_frame) "document.body.append(document.createElement('iframe')); frames[0].went = went; frames[0]." else "", script }) });
        _ = try page.hears("Debugger.paused", from, &.{});
        _ = try page.tell("Page.close", .{});
        _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        try expectSaid(other, "went on, closed false, true pagehide");
    };
}

test "a page at a breakpoint is asked before it is closed, and stands there still when it stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const other: Tab = .first(&fx);
    try other.go("/other");
    const page = try other.beside("/page");
    _ = try page.ok("Page.enable", .{});
    _ = try page.ok("Debugger.enable", .{});
    _ = try page.ok("Runtime.evaluate", .{ .expression = log ++ "; onbeforeunload = e => e.preventDefault()", .userGesture = true });
    var from = fx.rec.log.items.len;
    try page.run(callbacks[0]);
    _ = try page.hears("Debugger.paused", from, &.{});
    for ([_]bool{ false, true }) |leaves| {
        from = fx.rec.log.items.len;
        const closing = try page.tell("Page.close", .{});
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{.{ .path = "params.type", .equals = "beforeunload" }});
        try testing.expect(fx.rec.responseIndex(closing) != null);
        _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = leaves });
        // (Still paused: an answer comes from below the script.)
        if (!leaves) try testing.expectEqualStrings("undefined", cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = "localStorage.said" }), "result.type").?);
    }
    _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
    try expectSaid(other, "went on, closed false, true pagehide");
}

test "a client closes a page whose callback has called a script of another page, which stands at a breakpoint" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const client: Tab = .browser(&fx);
    const page = try Tab.first(&fx).beside("/page");
    _ = try client.ok("Target.setDiscoverTargets", .{ .discover = true });
    try page.run(log);
    _ = try page.ok("Runtime.evaluate", .{ .expression = "opened = open('/other')", .userGesture = true });
    const popup = try page.popup("/other");
    try popup.expect("complete", "new Promise(done => document.readyState === 'complete' ? done('complete') : addEventListener('load', () => done('complete')))");
    _ = try popup.ok("Debugger.enable", .{});
    try popup.run("function stop() { debugger; document.title = 'it went on' }");
    const from = fx.rec.log.items.len;
    try page.run("setTimeout(() => { opened.stop(); went() })");
    _ = try popup.hears("Debugger.paused", from, &.{});
    _ = try page.tell("Page.close", .{});
    // The client hears it at once: the other page is still paused.
    _ = try client.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
    try testing.expect(fx.rec.eventIndex("Debugger.resumed", popup.session, from, &.{}) == null);
    _ = try popup.ok("Debugger.resume", .{});
    try expectSaid(popup, "went on, closed true, true pagehide");
    try popup.expect("it went on", "document.title");
}
