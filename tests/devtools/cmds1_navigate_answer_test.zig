//! A client's Page.navigate is answered, whatever becomes of the navigation: one to a `javascript:` address, which makes no navigation that
//! anybody hears of (GitHub #1849), and one that waits in a popup for its client and that the opener's script replaces as it goes on (GitHub #1850).
//!
//! Chrome 160 answers each at once with `net::ERR_ABORTED`, the first without a loaderId. Firefox and Safari have no such command.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const daemon_mod = @import("cmds1_mcp_daemon.zig");

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe id=f src=/plain></iframe>", "" },
    .{ "/plain", "<!doctype html><title>plain</title>", "" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
    .{ "/client", "<!doctype html><title>client</title>", "" },
};

fn expectAborted(answer: std.json.Value) !void {
    errdefer std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
    try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(answer, "result.errorText") orelse "no error");
}

test "Page.navigate to a javascript: address is answered at once, and its script runs" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const tree = try page.ok("Page.getFrameTree", .{});
    const frame = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    // Its value is no text, and the page stays.
    var answer = try page.ask("Page.navigate", .{ .url = "javascript:void(top.ran = 1)" });
    try expectAborted(answer);
    try testing.expectEqual(null, cdp.at(answer, "result.loaderId"));
    try page.expect("1 /page", "new Promise(r => { const l = () => window.ran ? r(ran + ' ' + location.pathname) : setTimeout(l, 1); l() })");
    try expectAborted(try page.ask("Page.navigate", .{ .url = "javascript:void(top.ran = 2)", .frameId = frame }));
    try page.expect("2 /plain", "new Promise(r => { const l = () => ran == 2 ? r(ran + ' ' + f.contentWindow.location.pathname) : setTimeout(l, 1); l() })");
    // Its value is a document.
    try expectAborted(try page.ask("Page.navigate", .{ .url = "javascript:'<p>made'", .frameId = frame }));
    try page.expect("made", "new Promise(r => { const l = () => f.contentDocument.body?.textContent == 'made' ? r('made') : setTimeout(l, 1); l() })");
    // It goes elsewhere: that navigation is another, and the client hears of it.
    const from = fx.rec.log.items.len;
    answer = try page.ask("Page.navigate", .{ .url = "javascript:void(location.href = '/other')" });
    try expectAborted(answer);
    _ = try page.hears("Page.loadEventFired", from, &.{});
    try page.expect("/other", "location.pathname");
}

test "Page.navigate of a popup that waits for its client is answered though the opener takes the popup elsewhere" {
    for ([_][]const u8{ "w.location = '/other'", "w.location.replace('/other')", "w.document.open(), w.document.write('<title>written</title>'), w.document.close()", "w.close()" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        _ = try Tab.browser(&fx).ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
        const from = fx.rec.log.items.len;
        // open() waits for the popup's client (GitHub #1245), and the script goes on as it lets the popup go.
        const opens = try page.tell("Runtime.evaluate", .{ .expression = try page.format("w = window.open('/plain'); {s}; 'gone on'", .{script}), .userGesture = true });
        const told = fx.rec.at(try Tab.browser(&fx).hears("Target.attachedToTarget", from, &.{.{ .path = "params.waitingForDebugger", .equals = "true" }}));
        const popup: Tab = .{ .fx = &fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
        const reloads = try popup.tell("Page.reload", .{});
        const navigates = try popup.tell("Page.navigate", .{ .url = try page.format("{s}/client", .{fx.origin}) });
        _ = try popup.tell("Runtime.runIfWaitingForDebugger", .{});
        try testing.expectEqualStrings("gone on", cdp.stringAt(fx.rec.at(try page.answerAt(opens)), "result.result.value").?);
        const answer = fx.rec.at(try popup.answerAt(navigates));
        _ = try popup.answerAt(reloads);
        // (A popup that has closed takes its session with it.)
        if (cdp.at(answer, "error") == null) try expectAborted(answer);
    }
}

test "navigate_page to a javascript: address says that no page came of it, and does not wait" {
    var d: daemon_mod.Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/page");
    var client: daemon_mod.Client = try .come(&d);
    try client.expect("Unable to navigate in the selected page: net::ERR_ABORTED at javascript:void(window.ran = 1).", "navigate_page", "{\"pageId\":1,\"type\":\"url\",\"url\":\"javascript:void(window.ran = 1)\"}");
    try client.expect("1", "evaluate_script", "{\"pageId\":1,\"function\":\"() => window.ran\"}");
}
