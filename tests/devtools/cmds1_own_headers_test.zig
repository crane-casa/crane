//! A header that a client gives its page's requests goes out in the place of the browser's own of that name (GitHub #1752):
//! Network.setExtraHTTPHeaders, Playwright's `extraHTTPHeaders`, Puppeteer's setExtraHTTPHeaders(). Both went out, in two lines. RFC 6265
//! allows one Cookie line, and a server that joins two with a comma can read neither.
//!
//! What the browsers send for each of these is in wpt-results/lanes/cmds1/evidence/names/doubled-all.txt and evidence/websocket/
//! forbidden2-all.txt: of a client's Cookie beside the page's own, Firefox 162 the client's, Chrome 160 and WebKit 27.2 the page's; none
//! of them two lines ([ruling cmds1-49], [ruling cmds1-50]).

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><body>", "" },
    // The answer is the head of the request.
    .{ "/said", events.echo, "Access-Control-Allow-Origin: *\r\n" },
    .{ "/kept", events.echo, "Set-Cookie: later=3\r\n" },
    .{ "/moved", "", "Location: /said\r\n" },
    .{ "/worker.js", "oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onfetch = e => e.respondWith(fetch(e.request))", "" },
};

const set = "Network.setExtraHTTPHeaders";

const Scene = struct {
    fx: events.Fixture = .{},
    page: Tab = undefined,

    fn start(self: *Scene) !void {
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.page = .first(&self.fx);
        _ = try self.page.ok("Network.enable", .{});
        try self.page.go("/page");
        _ = try self.page.says("document.cookie = 'jar=1'");
    }

    /// The head of the request that `expression` comes to has each of `expected`, once; null: none of that name.
    fn expect(self: *Scene, expression: []const u8, expected: []const struct { []const u8, ?[]const u8 }) !void {
        const head = try self.page.says(expression);
        errdefer std.debug.print("{s}\n{s}\n", .{ expression, head });
        for (expected) |row| try events.expectHeader(head, row[0], row[1]);
    }
};

/// A request that says what it was.
const fetched = "fetch('/said').then(answer => answer.text())";

test "a header that a client gives a page's requests is sent once, in the place of the browser's own" {
    var scene: Scene = .{};
    try scene.start();
    defer scene.fx.stop();
    // What is copied out of a browser's network panel, with a cookie: the four of Fetch Metadata are of one request, and stay each request's own.
    _ = try scene.page.ok(set, .{ .headers = .{
        .Cookie = "mine=2",
        .Origin = "http://other.test",
        .@"sec-ch-ua" = "\"X\";v=\"1\"",
        .@"sec-ch-ua-mobile" = "?1",
        .@"sec-ch-ua-platform" = "\"Y\"",
        .@"Sec-Fetch-Site" = "none",
        .@"Sec-Fetch-Mode" = "navigate",
        .@"Sec-Fetch-Dest" = "document",
        .@"Sec-Fetch-User" = "?1",
    } });
    try scene.page.go("/said");
    const post = "{ method: 'POST', body: 'x' }";
    // (The scripts run as by a user's act, which a navigation says.)
    for ([_]struct { []const u8, []const u8, []const u8, []const u8, ?[]const u8 }{
        .{ "document.documentElement.textContent", "none", "navigate", "document", "?1" },
        .{ "new Promise(done => { const f = document.createElement('iframe'); f.onload = () => done(f.contentDocument.documentElement.textContent); f.src = '/said'; document.body.append(f) })", "same-origin", "navigate", "iframe", "?1" },
        .{ fetched, "same-origin", "cors", "empty", null },
        .{ "fetch('/said', " ++ post ++ ").then(answer => answer.text())", "same-origin", "cors", "empty", null },
        .{ "fetch('/moved', " ++ post ++ ").then(answer => answer.text())", "same-origin", "cors", "empty", null },
        .{ "(async () => { await navigator.serviceWorker.register('/worker.js'); if (!navigator.serviceWorker.controller) await new Promise(done => navigator.serviceWorker.oncontrollerchange = done); return (await fetch('/said')).text() })()", "same-origin", "cors", "empty", null },
    }) |row| try scene.expect(row[0], &.{
        .{ "Cookie", "mine=2" },
        .{ "Origin", "http://other.test" },
        .{ "sec-ch-ua", "\"X\";v=\"1\"" },
        .{ "sec-ch-ua-mobile", "?1" },
        .{ "sec-ch-ua-platform", "\"Y\"" },
        .{ "Sec-Fetch-Site", row[1] },
        .{ "Sec-Fetch-Mode", row[2] },
        .{ "Sec-Fetch-Dest", row[3] },
        .{ "Sec-Fetch-User", row[4] },
    });
}

test "the page's own cookies are kept while a client's Cookie goes out, and go out again after it" {
    var scene: Scene = .{};
    try scene.start();
    defer scene.fx.stop();
    _ = try scene.page.ok(set, .{ .headers = .{ .Cookie = "mine=2" } });
    try scene.expect("fetch('/kept').then(answer => answer.text())", &.{.{ "Cookie", "mine=2" }});
    // The answer set one, and the page sees its own alone.
    try scene.page.expect("jar=1; later=3", "document.cookie");
    try scene.expect(fetched, &.{.{ "Cookie", "mine=2" }});
    _ = try scene.page.ok(set, .{ .headers = struct {}{} });
    try scene.expect(fetched, &.{.{ "Cookie", "jar=1; later=3" }});
}

test "a client's header that no page may set asks no other server for leave, and one that a page may set does" {
    var scene: Scene = .{};
    try scene.start();
    defer scene.fx.stop();
    const elsewhere = try scene.page.format("fetch('http://localhost:{d}/said').then(answer => answer.text(), error => error.name)", .{scene.fx.site.listener.port()});
    _ = try scene.page.ok(set, .{ .headers = .{ .Cookie = "mine=2", .@"Sec-Test" = "a" } });
    try scene.expect(elsewhere, &.{ .{ "Cookie", "mine=2" }, .{ "Sec-Test", "a" }, .{ "Origin", scene.fx.origin } });
    // The other server allows no header at all.
    _ = try scene.page.ok(set, .{ .headers = .{ .Cookie = "mine=2", .@"X-Test" = "a" } });
    try scene.page.expect("TypeError", elsewhere);
}
