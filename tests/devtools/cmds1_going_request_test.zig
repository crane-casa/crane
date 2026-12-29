//! A page that is being left, or closed, waits for no server (GitHub #1881): a synchronous XMLHttpRequest in its `beforeunload`,
//! `pagehide`, `visibilitychange` or `unload` is a network error at once, and nothing is asked for. A tab whose page asked a server that did
//! not answer stayed for as long as that said nothing, and so did the page that a link had left.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/hang", "never", "" },
};

/// The page asks for /hang as it goes, and sends word of what comes of it. (At any other time it may ask.)
const asks_as_it_goes =
    \\(() => {
    \\  for (const name of ['beforeunload', 'pagehide', 'visibilitychange', 'unload']) (name[0] == 'v' ? document : window).addEventListener(name, () => {
    \\    const request = new XMLHttpRequest();
    \\    request.open('GET', '/hang', false);
    \\    try { request.send(); navigator.sendBeacon('/' + name + '/answered'); } catch (error) { navigator.sendBeacon('/' + name + '/' + error.name); }
    \\  });
    \\  const request = new XMLHttpRequest();
    \\  request.open('GET', '/page', false);
    \\  request.send();
    \\  return request.status;
    \\})()
;

test "a page that is left or closed makes no synchronous request" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try asksForNothing(pages_in);
    }
}

fn asksForNothing(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    fx.site.hold("/hang");
    defer fx.site.letGo();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    for ([_][]const u8{ "a link", "Target.closeTarget", "Page.close" }) |way| {
        errdefer std.debug.print("{s}\n", .{way});
        const page = try Tab.first(&fx).opened("/page", null);
        try page.expect("200", asks_as_it_goes);
        const from = fx.rec.log.items.len;
        if (way[0] == 'a') {
            try page.run("setTimeout(() => location.href = '/next')");
            _ = try page.hears("Page.frameNavigated", from, &.{.{ .path = "params.frame.url", .equals = try page.format("{s}/next", .{fx.origin}) }});
        } else {
            _ = if (way[0] == 'T') try browser.ok(way, .{ .targetId = page.target }) else try page.ok(way, .{});
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        }
        for ([_][]const u8{ "/beforeunload/NetworkError", "/pagehide/NetworkError", "/visibilitychange/NetworkError" }, 0..) |word, i| {
            // (Target.closeTarget does not ask the page.)
            if (i == 0 and way[0] == 'T') continue;
            if (!fx.site.awaitAsked(word)) return error.NoWord;
        }
        const asked = try fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        errdefer std.debug.print("{s}\n", .{asked});
        try testing.expect(std.mem.indexOf(u8, asked, "/hang") == null);
    }
}

test "what a page sends by a beacon and by a request that is kept alive, as it is left or closed, arrives" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try sends(pages_in);
    }
}

fn sends(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = @import("give_up").floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    for ([_][]const u8{ "a link", "Target.closeTarget", "Page.close" }) |way| {
        errdefer std.debug.print("{s}\n", .{way});
        const page = try Tab.first(&fx).opened("/page", null);
        try page.run(
            \\for (const name of ['beforeunload', 'pagehide', 'visibilitychange', 'unload']) (name[0] == 'v' ? document : window).addEventListener(name, () => {
            \\  navigator.sendBeacon('/beacon/' + name, 'last word');
            \\  fetch('/kept/' + name, { method: 'POST', body: 'last word', keepalive: true });
            \\});
        );
        const from = fx.rec.log.items.len;
        if (way[0] == 'a') {
            try page.run("setTimeout(() => location.href = '/next')");
        } else {
            _ = if (way[0] == 'T') try browser.ok(way, .{ .targetId = page.target }) else try page.ok(way, .{});
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        }
        for ([_][]const u8{ "beforeunload", "pagehide", "visibilitychange", "unload" }, 0..) |name, i| {
            // (Target.closeTarget does not ask the page. One that a link leaves is kept for going back to, and has no unload.)
            if ((i == 0 and way[0] == 'T') or (i == 3 and way[0] == 'a')) continue;
            for ([_][]const u8{ "beacon", "kept" }) |by| if (!fx.site.awaitAsked(try page.format("/{s}/{s}", .{ by, name }))) return error.NoWord;
        }
        testing.allocator.free(try fx.site.takeAsked(testing.allocator));
    }
}
