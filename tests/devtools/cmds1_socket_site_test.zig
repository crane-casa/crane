//! What a WebSocket's opening handshake says of who opens it, `Sec-Fetch-Site`: "same-origin" for a page and its own server, as Firefox
//! 162 and WebKit 27.2 say it (Chrome 160 sends none of these headers with a socket). Crane said "cross-site" of every socket, so that a
//! server which refuses other sites' requests refused its own pages' sockets (GitHub #1753). Asked of the four on December 26, 2026:
//! wpt-results/lanes/cmds1/evidence/names/wsmeta-all.txt, wssite-all.txt.
//!
//! The cookies go by another question, whether a frame around the page is of another site, and were right.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const proxy = @import("evt657_proxy.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const LeakChecked = @import("f3_worker_fixture.zig").LeakChecked;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><body><script>
        \\said = address => new Promise(done => { const s = new WebSocket(address); s.onmessage = e => done(e.data); s.onerror = () => done('no socket') });
        \\worker = address => new Promise(done => { const w = new Worker('/worker.js'); w.onmessage = e => done(e.data); w.postMessage(address) });
        \\frame = (page, address) => new Promise(done => { const f = document.createElement('iframe'); f.onload = () => f.contentWindow.postMessage(address, '*'); onmessage = e => done(e.data); f.src = page; document.body.append(f) });
        \\if (parent !== self) onmessage = async e => e.source.postMessage(await said(e.data), '*');
        \\</script>
        ,
        "Set-Cookie: strict=1; SameSite=Strict\r\nSet-Cookie: lax=1; SameSite=Lax\r\nSet-Cookie: plain=1\r\nSet-Cookie: none=1; SameSite=None; Secure\r\n",
    },
    .{ "/worker.js", "onmessage = e => { new WebSocket(e.data).onmessage = said => postMessage(said.data) }", "" },
    .{ "/socket", events.socket, "" },
};

const every_cookie = "strict=1; lax=1; plain=1; none=1";

/// The handshake `head` says that `site` opened the socket, and has `cookies`.
fn expectSaid(head: []const u8, site: []const u8, cookies: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{head});
    try testing.expectEqualStrings(site, events.header(head, "Sec-Fetch-Site") orelse "none given");
    try testing.expectEqualStrings("websocket", events.header(head, "Sec-Fetch-Mode") orelse "none given");
    try testing.expectEqualStrings(cookies, events.header(head, "Cookie") orelse "");
}

test "a WebSocket says whose page opens it: its own server's, one of the same site, or another's" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const port = fx.site.listener.port();
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "127.0.0.1", "127.0.0.1", "same-origin", every_cookie },
        .{ "a.localhost", "a.localhost", "same-origin", every_cookie },
        .{ "a.localhost", "shop.a.localhost", "same-site", every_cookie },
        .{ "a.localhost", "b.localhost", "cross-site", "none=1" },
        .{ "localhost", "127.0.0.1", "cross-site", "none=1" },
    }) |row| {
        errdefer std.debug.print("a page of {s}, a socket to {s}\n", .{ row[0], row[1] });
        // The server's cookies first.
        for ([_][]const u8{ row[1], row[0] }) |host| try page.go(try page.format("http://{s}:{d}/page", .{ host, port }));
        for ([_][]const u8{ "said", "worker" }) |by| try expectSaid(try page.says(try page.format("{s}('ws://{s}:{d}/socket')", .{ by, row[1], port })), row[2], row[3]);
    }
    // A frame in a page of another site is of its own server all the same, as for its fetch(); its cookies are not a page's.
    try page.go(try page.format("http://localhost:{d}/page", .{port}));
    try expectSaid(try page.says(try page.format("frame('{s}/page', 'ws://127.0.0.1:{d}/socket')", .{ fx.origin, port })), "same-origin", "none=1");
}

test "a wss: socket says whose page opens it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: proxy.Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();
    try tab.expectNavigate("https://site.test/", "");
    const site = "const site = (host) => new Promise((done) => { const s = new WebSocket(`wss://${host}/socket-site`); s.onmessage = (e) => { s.close(); done(e.data); }; s.onerror = () => done('no socket'); });\n";
    try tab.expectEvaluate(site ++ "site('site.test')", "same-origin");
    try tab.expectEvaluate("site('site.test:8443')", "same-site");
    try tab.expectEvaluate("site('shop.site.test')", "same-site");
    try tab.expectEvaluate("site('other.test')", "cross-site");
}
