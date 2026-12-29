//! An icon that was not there is asked for once (GitHub #1678): a site without
//! an icon was asked for `/favicon.ico` by each of its pages, and the client's
//! console said "Failed to load resource" for each.
//!
//! What the browsers do with three pages of such a site, asked with Playwright
//! 1.66.1 on December 26, 2026 (wpt-results/lanes/cmds1/evidence/names/
//! favicon-all.txt): Chrome 160 asks at the first page and tells its client
//! once; Firefox 162 asks at each page and tells its client never; WebKit 27.2
//! as Playwright drives it asks at none.
//!
//! Crane remembers it for one browser context, and in it for one top-level
//! site: another context asks for itself, so that a site cannot tell by a
//! request that does not come that the two are one browser's. The client's
//! console says it once, as Chrome's: a test suite has a context for each of
//! its tests, and one line for a site without an icon.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const gone = events.status_line ++ "404 Not Found\r\n";

const pages = [_]events.Page{
    .{ "/a", "<!doctype html><title>a</title>", "" },
    .{ "/b", "<!doctype html><title>b</title>", "" },
    .{ "/c", "<!doctype html><title>c</title>", "" },
    .{ "/favicon.ico", "no icon", gone },
    // Icons of the pages' own: one that is not there, one that will never be again, and one
    // whose server has a bad moment.
    .{ "/own", "<!doctype html><title>own</title><link rel=icon href=/gone.png>", "" },
    .{ "/own/too", "<!doctype html><title>too</title><link rel=icon href=/gone.png>", "" },
    .{ "/gone.png", "no icon", gone ++ "Access-Control-Allow-Origin: *\r\n" },
    .{ "/never", "<!doctype html><title>never</title><link rel=icon href=/never.png>", "" },
    .{ "/never.png", "no icon", events.status_line ++ "410 Gone\r\n" },
    .{ "/broken", "<!doctype html><title>broken</title><link rel=icon href=/broken.png>", "" },
    .{ "/broken.png", "no icon", events.status_line ++ "503 Service Unavailable\r\n" },
    // One whose address is longer than anybody remembers it.
    .{ "/long", "<!doctype html><title>long</title><link rel=icon href=/long.png?" ++ &@as([70_000]u8, @splat('x')) ++ ">", "" },
    // A page of another site, by the server's other name, with the same icon: by CORS, for an
    // answer of another origin that is a page is withheld from an image (Fetch's ORB).
    .{ "/across", "<!doctype html><title>across</title><script>document.write('<link rel=icon crossorigin href=http://127.0.0.1:' + location.port + '/gone.png>')</script>", "" },
};

/// A session that hears of its page's requests and of the lines that the browser writes for it.
fn listening(tab: Tab) !Tab {
    _ = try tab.ok("Network.enable", .{});
    _ = try tab.ok("Log.enable", .{});
    return tab;
}

/// The page is past the moment at which it asks for its icon: an idle period after its load
/// event, and the task that this one queues. Twice, since the first may have begun before.
fn settled(tab: Tab) !void {
    for (0..2) |_| _ = try tab.says("new Promise(done => requestIdleCallback(() => setTimeout(done)))");
}

/// How often the page has asked for `icon` since `from`, and how many lines of the log are of it.
fn told(tab: Tab, icon: []const u8, from: usize) ![]const u8 {
    const url = try tab.format("{s}{s}", .{ tab.fx.origin, icon });
    var counts: [2]usize = @splat(0);
    for ([_][]const u8{ "Network.requestWillBeSent", "Log.entryAdded" }, [_][]const u8{ "params.request.url", "params.entry.url" }, &counts) |method, path, *count| {
        var at = from;
        while (tab.fx.rec.eventIndex(method, tab.session, at, &.{.{ .path = path, .equals = url }})) |index| : (at = index + 1) count.* += 1;
    }
    return tab.format("{d} asked, {d} told", .{ counts[0], counts[1] });
}

/// The page asks for `icon` once, which is not there, and the client is told of it as `words` has it: `from` is where the log was before
/// the page was loaded.
fn asks(tab: Tab, icon: []const u8, from: usize, words: []const u8) !void {
    const url = try tab.format("{s}{s}", .{ tab.fx.origin, icon });
    const sent = try tab.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.request.url", .equals = url }});
    const id = cdp.stringAt(tab.fx.rec.at(sent), "params.requestId").?;
    // Its answer is over: what comes after knows of it.
    _ = try tab.hears("Network.loadingFinished", sent, &.{.{ .path = "params.requestId", .equals = id }});
    try settled(tab);
    try testing.expectEqualStrings(words, try told(tab, icon, from));
}

fn asksFor(tab: Tab, icon: []const u8, from: usize) !void {
    return asks(tab, icon, from, "1 asked, 1 told");
}

/// The page asks for no `icon`, whose lack is known.
fn knowsOf(tab: Tab, icon: []const u8, from: usize) !void {
    try settled(tab);
    try testing.expectEqualStrings("0 asked, 0 told", try told(tab, icon, from));
}

fn reload(tab: Tab, past_the_cache: bool) !usize {
    const from = tab.fx.rec.log.items.len;
    _ = try tab.ok("Page.reload", .{ .ignoreCache = past_the_cache });
    _ = try tab.fx.rec.awaitEvent("Page.loadEventFired", tab.session, from, &.{});
    return from;
}

test "a site that has no icon is asked for it by its first page alone" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        var from = fx.rec.log.items.len;
        try tab.go("/a");
        try asksFor(tab, "/favicon.ico", from);
        for ([_][]const u8{ "/b", "/c", "/a" }) |path| {
            errdefer std.debug.print("{s}\n", .{path});
            from = fx.rec.log.items.len;
            try tab.go(path);
            try knowsOf(tab, "/favicon.ico", from);
        }
        // Another tab of the same context knows it too.
        const second = try listening(try tab.beside("/b"));
        from = fx.rec.log.items.len;
        try second.go("/c");
        try knowsOf(second, "/favicon.ico", from);
    }
}

test "a reload past the cache asks for the icon that was not there once more, and a plain one does not" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        var from = fx.rec.log.items.len;
        try tab.go("/a");
        try asksFor(tab, "/favicon.ico", from);
        try knowsOf(tab, "/favicon.ico", try reload(tab, false));
        try asksFor(tab, "/favicon.ico", try reload(tab, true));
        from = fx.rec.log.items.len;
        try tab.go("/b");
        try knowsOf(tab, "/favicon.ico", from);
        // The client empties the browser's caches: this is one of them.
        _ = try tab.ok("Network.clearBrowserCache", .{});
        from = fx.rec.log.items.len;
        try tab.go("/c");
        try asks(tab, "/favicon.ico", from, "1 asked, 0 told");
    }
}

test "a page's own icon that is not there is asked for once, and one whose server fails each time" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        for ([_][3][]const u8{ .{ "/own", "/own/too", "/gone.png" }, .{ "/never", "/never", "/never.png" } }) |case| {
            errdefer std.debug.print("{s}\n", .{case[2]});
            var from = fx.rec.log.items.len;
            try tab.go(case[0]);
            try asksFor(tab, case[2], from);
            from = fx.rec.log.items.len;
            try tab.go(case[1]);
            try knowsOf(tab, case[2], from);
            // No page falls back to the site's own icon, since each names one.
            try testing.expectEqualStrings("0 asked, 0 told", try told(tab, "/favicon.ico", 0));
        }
        for (0..2) |_| {
            const from = fx.rec.log.items.len;
            try tab.go("/broken");
            try asksFor(tab, "/broken.png", from);
        }
    }
}

test "a page of another site asks for the icon itself" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        var from = fx.rec.log.items.len;
        try tab.go("/own");
        try asksFor(tab, "/gone.png", from);
        const across = try tab.format("http://localhost{s}/across", .{fx.origin["http://127.0.0.1".len..]});
        for ([_][]const u8{ "1 asked, 0 told", "0 asked, 0 told" }) |words| {
            from = fx.rec.log.items.len;
            try tab.go(across);
            if (words[0] == '1') try asks(tab, "/gone.png", from, words) else try knowsOf(tab, "/gone.png", from);
        }
    }
}

test "another browser context asks for the icon itself, and the client is told of it no second time" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        var from = fx.rec.log.items.len;
        try tab.go("/a");
        try asksFor(tab, "/favicon.ico", from);
        const made = try Tab.browser(&fx).ok("Target.createBrowserContext", .{});
        const other = try listening(try tab.opened("about:blank", cdp.stringAt(made, "browserContextId").?));
        from = fx.rec.log.items.len;
        try other.go("/a");
        try asks(other, "/favicon.ico", from, "1 asked, 0 told");
        from = fx.rec.log.items.len;
        try other.go("/b");
        try knowsOf(other, "/favicon.ico", from);
        // Whoever reloads past the cache wants to hear of it.
        try asksFor(other, "/favicon.ico", try reload(other, true));
    }
}

test "a page whose icon has an address that is longer than anybody remembers it goes on" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{};
        fx.own_processes = in_own_process;
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try listening(.first(&fx));
        for (0..2) |_| {
            try tab.go("/long");
            try settled(tab);
            try testing.expectEqualStrings("long", try tab.says("document.title"));
        }
    }
}
