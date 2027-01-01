//! `chrome://newtab/` and `chrome://new-tab-page/`, the address of a new tab, give an empty page at that address, which is what a new tab
//! shows in Crane (GitHub #2027): to a client, the MCP server and the command line, as in Chrome. No page of the web goes there. Any other
//! page of that scheme is one that the browser has not: a client gets its error page, as in Chrome for a name that it has no page for. Lighthouse
//! leaves a page for `chrome://terms` and waits for the load event of whatever stands there (GitHub #2460).
//!
//! No specification has the scheme. Firefox's own address is `about:newtab`; Safari has none.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const daemon_mod = @import("cmds1_mcp_daemon.zig");

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><a id=link href='chrome://newtab/'>a new tab</a> <a id=there href='/there'>by way of a server</a>", "" },
    .{ "/there", "", "Location: chrome://newtab/\r\n" },
    .{ "/framing", "<!doctype html><title>framing</title><iframe id=f src='chrome://newtab/'></iframe>", "" },
};

const here = "[location.href, document.readyState, document.title, document.body.childNodes.length].join(' ')";

test "a client goes to the address of a new tab, back, and there again" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    for ([_][]const u8{ "chrome://newtab/", "chrome://new-tab-page/", "chrome://newtab" }) |address| {
        errdefer std.debug.print("{s}\n", .{address});
        const from = fx.rec.log.items.len;
        const answer = try page.ok("Page.navigate", .{ .url = address });
        try testing.expectEqualStrings("no error", cdp.stringAt(answer, "errorText") orelse "no error");
        try testing.expect(cdp.stringAt(answer, "loaderId") != null);
        _ = try page.hears("Page.loadEventFired", from, &.{});
        const expected = try page.format("{s} complete  0", .{address});
        try page.expect(expected, here);
        // It is nobody's: no storage, and no other page's.
        try page.expect("null SecurityError", "(() => { try { return origin + ' ' + typeof localStorage } catch (e) { return origin + ' ' + e.name } })()");
        for ([_][]const u8{ "location.reload()", "history.go(0)" }) |script| {
            const again = fx.rec.log.items.len;
            try page.run(script);
            _ = try page.hears("Page.loadEventFired", again, &.{});
            try page.expect(expected, here);
        }
    }
    // It stands in the history as any page does.
    var from = fx.rec.log.items.len;
    try page.run("history.go(-3)");
    _ = try page.hears("Page.frameNavigated", from, &.{});
    try page.expect("/page", "location.pathname");
    from = fx.rec.log.items.len;
    try page.run("history.forward()");
    _ = try page.hears("Page.frameNavigated", from, &.{});
    try page.expect("chrome://newtab/", "location.href");
    // A tab that opens there.
    const made = try Tab.browser(&fx).ok("Target.createTarget", .{ .url = "chrome://newtab/" });
    const tab = try (Tab{ .fx = &fx, .target = cdp.stringAt(made, "targetId").? }).another();
    try tab.expect("chrome://newtab/", "new Promise(there => { const look = () => location.href != 'about:blank' ? there(location.href) : setTimeout(look, 1); look() })");
}

test "a page of the browser's own that it has not ends at an error page, and an address that nobody has nowhere" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    for ([_][]const u8{ "chrome://terms", "chrome://version/", "chrome://newtab/more", "chrome://newtabs/" }) |address| {
        errdefer std.debug.print("{s}\n", .{address});
        const from = fx.rec.log.items.len;
        try testing.expectEqualStrings("net::ERR_INVALID_URL", cdp.stringAt(try page.ok("Page.navigate", .{ .url = address }), "errorText") orelse "no error");
        _ = try page.hears("Page.loadEventFired", from, &.{});
        try page.expect("chrome-error://chromewebdata/", "location.href");
    }
    try page.go("/page");
    for ([_][]const u8{ "chrome:newtab", "nothing://here/", "nothing://newtab/" }) |address| {
        errdefer std.debug.print("{s}\n", .{address});
        try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(try page.ok("Page.navigate", .{ .url = address }), "errorText") orelse "no error");
        try page.expect("/page", "location.pathname");
    }
}

test "no page goes to the address of a new tab, opens it or has it in a frame" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Log.enable", .{});
    for ([_][]const u8{ "link.click()", "there.click()", "location.href = 'chrome://newtab/'", "location.replace('chrome://new-tab-page/')", "navigation.navigate('chrome://newtab/').finished.catch(() => {})" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        const from = fx.rec.log.items.len;
        try page.run(script);
        const said = fx.rec.at(try page.hears("Log.entryAdded", from, &.{}));
        try testing.expect(std.mem.startsWith(u8, cdp.stringAt(said, "params.entry.text").?, "Failed to launch 'chrome://new"));
        try fx.settle();
        try page.expect("/page", "location.pathname");
        try testing.expectEqual(null, fx.rec.eventIndex("Page.frameNavigated", page.session, from, &.{}));
    }
    try page.expect("TypeError", "fetch('chrome://newtab/').then(() => 'an answer', e => e.name)");
    // A popup stays where it begins, and a frame too, whoever takes it there.
    try page.expect("about:blank", "(async () => { const w = open('chrome://newtab/'); await new Promise(r => setTimeout(r, 50)); const at = w.location.href; w.close(); return at })()");
    try page.go("/framing");
    try fx.settle();
    try page.expect("about:blank", "f.contentWindow.location.href");
    const tree = try page.ok("Page.getFrameTree", .{});
    const frame = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(try page.ok("Page.navigate", .{ .url = "chrome://newtab/", .frameId = frame }), "errorText") orelse "no error");
    try page.expect("about:blank", "f.contentWindow.location.href");
}

test "the MCP server's navigate_page and new_page go to the address of a new tab" {
    var d: daemon_mod.Daemon = .{};
    try d.start(&pages, .{});
    defer d.stop();
    try d.open("/page");
    var client: daemon_mod.Client = try .come(&d);
    try client.expect("Successfully navigated to chrome://newtab/.", "navigate_page", "{\"pageId\":1,\"type\":\"url\",\"url\":\"chrome://newtab/\"}");
    try client.expect("1: chrome://newtab/ [selected]", "list_pages", "{}");
    try client.expect("2: chrome://new-tab-page/ [selected]", "new_page", "{\"url\":\"chrome://new-tab-page/\"}");
}
