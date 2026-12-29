//! A page that could not be loaded is told as what it is (GitHub #1551): the document that says so has an address of its own, which no site has,
//! and `unreachableUrl` is the one that failed. A client took it for a page of the site that loaded: a click on a dead link had led to
//! `http://site/dead`, as one on a good link leads to a page. The tab and its history have the address that was asked for, as an address bar
//! has: a reload, a step back to it and the same address again ask for that.
//!
//! Asked on December 29, 2026 (wpt-results/lanes/cmds1/t49-errorpage/evidence): Chrome 160 over DevTools, and it and Firefox 162 over WebDriver.
//! The document is at `chrome-error://chromewebdata/` in Chrome and at `about:neterror?...` in Firefox; the tab is at the address that failed in
//! both, with a reload and a Back to it asking for that again.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/one", "<!doctype html><title>one</title><a id=link href=/dead>go</a>", "" },
    .{ "/two", "<!doctype html><title>two</title>", "" },
    // It is there, once nobody keeps a request for it from the site.
    .{ "/dead", "<!doctype html><title>it lives</title>", "" },
};

const error_page = "chrome-error://chromewebdata/";

/// The site cannot be reached at `/dead` from now on.
fn die(tab: Tab) !void {
    _ = try tab.ok("Fetch.enable", .{ .patterns = [_]struct { urlPattern: []const u8 }{.{ .urlPattern = "*/dead*" }} });
}

fn live(tab: Tab) !void {
    _ = try tab.ok("Fetch.disable", .{});
}

/// The request for `/dead` that comes at or after `from` fails, and its frame shows that: what `Page.frameNavigated` says of it.
fn failed(tab: Tab, from: usize) !std.json.Value {
    const paused = tab.fx.rec.at(try tab.hears("Fetch.requestPaused", from, &.{}));
    _ = try tab.ok("Fetch.failRequest", .{ .requestId = cdp.stringAt(paused, "params.requestId").?, .errorReason = "ConnectionRefused" });
    return cdp.at(tab.fx.rec.at(try tab.hears("Page.frameNavigated", from, &.{})), "params.frame").?;
}

/// `frame` is the error page's, for the site's `path`.
fn expectError(tab: Tab, path: []const u8, frame: std.json.Value) !void {
    try testing.expectEqualStrings(error_page, cdp.stringAt(frame, "url").?);
    try testing.expectEqual(null, cdp.at(frame, "urlFragment"));
    try testing.expectEqualStrings(try tab.format("{s}{s}", .{ tab.fx.origin, path }), cdp.stringAt(frame, "unreachableUrl") orelse "no unreachableUrl");
    try testing.expectEqualStrings("://", cdp.stringAt(frame, "securityOrigin").?);
}

/// The tab shows that `path` could not be loaded, and is there; `length` entries in its history.
fn expectThere(tab: Tab, path: []const u8, length: usize) !void {
    const url = try tab.format("{s}{s}", .{ tab.fx.origin, path });
    try expectError(tab, path, cdp.at(try tab.ok("Page.getFrameTree", .{}), "frameTree.frame").?);
    try tab.expect(error_page ++ " null", "document.URL + ' ' + origin");
    const info = try Tab.browser(tab.fx).ok("Target.getTargetInfo", .{ .targetId = tab.target });
    try testing.expectEqualStrings(url, cdp.stringAt(info, "targetInfo.url").?);
    const history = try tab.ok("Page.getNavigationHistory", .{});
    const entries = cdp.at(history, "entries").?.array.items;
    try testing.expectEqual(length, entries.len);
    try testing.expectEqualStrings(url, cdp.stringAt(entries[@intCast(cdp.at(history, "currentIndex").?.integer)], "url").?);
}

/// Page.navigate to `path`, which fails.
fn goDead(tab: Tab, path: []const u8) !void {
    const from = tab.fx.rec.log.items.len;
    const asked = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ tab.fx.origin, path }) });
    try expectError(tab, path, try failed(tab, from));
    try testing.expectEqualStrings("net::ERR_CONNECTION_REFUSED", cdp.stringAt(tab.fx.rec.at(try tab.answerAt(asked)), "result.errorText").?);
}

/// The step from here to the entry `by` further in the history.
fn step(tab: Tab, by: i64) !void {
    const history = try tab.ok("Page.getNavigationHistory", .{});
    const to: usize = @intCast(cdp.at(history, "currentIndex").?.integer + by);
    _ = try tab.ok("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(cdp.at(history, "entries").?.array.items[to], "id").?.integer });
}

test "a page that could not be loaded is at an address of its own, and says which one failed" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/one");
    try die(tab);
    // The client's address, then the page's link.
    try goDead(tab, "/dead#part");
    try expectThere(tab, "/dead#part", 2);
    try tab.goOn("/one");
    const from = fx.rec.log.items.len;
    try tab.run("link.click()");
    try expectError(tab, "/dead", try failed(tab, from));
    try expectThere(tab, "/dead", 4);
    // A page that is there says nothing of the kind.
    try tab.goOn("/two");
    const frame = cdp.at(try tab.ok("Page.getFrameTree", .{}), "frameTree.frame").?;
    try testing.expectEqualStrings(try tab.format("{s}/two", .{fx.origin}), cdp.stringAt(frame, "url").?);
    try testing.expectEqual(null, cdp.at(frame, "unreachableUrl"));
}

test "from a page that could not be loaded a reload, Back, Forward and the same address ask for the one that failed" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/one");
    try die(tab);
    try goDead(tab, "/dead");
    // Again, in the same entry; and with a fragment, which is no place in a page that is not there: it was one, and nobody asked the site.
    try goDead(tab, "/dead");
    try expectThere(tab, "/dead", 2);
    try goDead(tab, "/dead#part");
    try expectThere(tab, "/dead#part", 3);
    var from = fx.rec.log.items.len;
    _ = try tab.ok("Page.reload", .{});
    try expectError(tab, "/dead#part", try failed(tab, from));
    try expectThere(tab, "/dead#part", 3);
    // Back to the good page, and forward again.
    from = fx.rec.log.items.len;
    try step(tab, -2);
    _ = try tab.hears("Page.frameNavigated", from, &.{});
    try tab.expect("one", "document.title");
    from = fx.rec.log.items.len;
    try step(tab, 1);
    try expectError(tab, "/dead", try failed(tab, from));
    try expectThere(tab, "/dead", 3);
    // The site is there again.
    try live(tab);
    from = fx.rec.log.items.len;
    _ = try tab.ok("Page.reload", .{});
    _ = try tab.hears("Page.loadEventFired", from, &.{});
    try tab.expect("it lives", "document.title");
    try testing.expectEqual(null, cdp.at(try tab.ok("Page.getFrameTree", .{}), "frameTree.frame.unreachableUrl"));
}

test "a frame that could not be loaded says so, and its page is as it was" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/one");
    try die(tab);
    var from = fx.rec.log.items.len;
    try tab.run("f = document.createElement('iframe'); f.src = '/dead'; document.body.append(f);");
    try expectError(tab, "/dead", try failed(tab, from));
    // With a fragment it is asked for again.
    from = fx.rec.log.items.len;
    try tab.run("f.src = '/dead#part'");
    try expectError(tab, "/dead#part", try failed(tab, from));
    const tree = try tab.ok("Page.getFrameTree", .{});
    try testing.expectEqualStrings(try tab.format("{s}/one", .{fx.origin}), cdp.stringAt(tree, "frameTree.frame.url").?);
    try expectError(tab, "/dead#part", cdp.at(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame").?);
    try tab.expect("true", "f.contentDocument === null");
}
