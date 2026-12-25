//! An https site through an HTTP proxy (GitHub #1288). The proxy's answer to
//! CONNECT is no response to the request (RFC 9110 9.3.6), but curl hands its
//! header block on as it does a response's, and Crane took the first block for
//! the response's: the first response on each connection had the proxy's
//! headers, or none. A page's Set-Cookie set no cookie, a CORS read of another
//! host failed, a proxy that refused was the site that refused, and the
//! password of a proxy that asks for one went to the site, which never got it.
//!
//! Chrome 160.0.8195.19, for each case below: a proxy that opens the tunnel is
//! not seen; one that asks for a password (407) is answered in the CONNECT that
//! follows, and with no answer the load fails with ERR_INVALID_AUTH_CREDENTIALS;
//! one that refuses, with ERR_TUNNEL_CONNECTION_FAILED. For an http: URL the
//! proxy's 407 is the response, and is shown.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const proxy = @import("evt657_proxy.zig");

const LeakChecked = @import("f3_worker_fixture.zig").LeakChecked;
const Proxy = proxy.Proxy;
const Tab = proxy.Tab;

/// Ways for a page to reach other hosts.
const ways =
    \\const read = async (url) => { try { const r = await fetch(url); return [r.status, r.headers.get("x-one"), await r.text()].join(" "); } catch (e) { return String(e); } };
    \\const socket = (url) => new Promise((done) => { const s = new WebSocket(url); s.onmessage = (e) => { s.close(); done(e.data); }; s.onerror = () => done("no socket"); });
    \\
;

test "the first response of an https site through a proxy is the site's, whatever the proxy says as it opens the tunnel" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.expectNavigate("https://site.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
    // The first request of a connection each.
    try tab.expectEvaluate(ways ++ "read('https://silent.test/read')", "200 one read");
    try tab.expectEvaluate("read('https://named.test/read')", "200 one read");
    try tab.expectEvaluate("socket('wss://silent.test/socket')", "hello");
    try tab.expectEvaluate("socket('wss://named.test/socket')", "hello");
    try tab.expectNavigate("https://named.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
}

test "a proxy that refuses the tunnel is not the site: the load fails and nothing of its answer is kept" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    // One that asks for a password and gets none refuses as well.
    try tab.expectNavigate("https://asks.test/", "net::ERR_INVALID_AUTH_CREDENTIALS");
    try tab.expectNavigate("https://refuses.test/", "net::ERR_TUNNEL_CONNECTION_FAILED");
    for (tab.fx.client.?.queued.items) |text| {
        if (std.mem.indexOf(u8, text, "refuses.test") != null) try testing.expect(std.mem.indexOf(u8, text, "Network.responseReceived\"") == null);
    }
    try tab.expectNavigate("https://site.test/", "");
    try tab.expectEvaluate(ways ++ "read('https://refuses.test/read')", "TypeError: Failed to fetch");
    try tab.expectEvaluate("read('https://asks.test/read')", "TypeError: Failed to fetch");
    const kept = try tab.fx.call("Network.getCookies", "{\"urls\":[\"https://refuses.test/\",\"https://asks.test/\"]}", tab.session);
    defer kept.deinit();
    try testing.expectEqual(@as(usize, 0), cdp.at(kept.value, "result.cookies").?.array.items.len);
}

test "a proxy that asks for a password has it in the CONNECT that follows, and no site ever sees it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.fx.ok("Network.enable", "{}", tab.session);
    try testing.expectEqual(@as(usize, 1), try tab.navigateAnswering("https://asks.test/", &.{"p"}));
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
    // Of the proxy's answer to CONNECT the client is told nothing: the request's first answer is the site's (GitHub #1371).
    var buffer: [64]u8 = undefined;
    const id = try tab.fx.client.?.requestIdFor("https://asks.test/", &buffer);
    const answer = try tab.fx.client.?.waitNetworkEventFor("Network.responseReceivedExtraInfo", .{ .request_id = id });
    defer answer.deinit();
    try testing.expectEqual(@as(i64, 200), cdp.at(answer.value, "params.statusCode").?.integer);
    try testing.expectEqual(@as(usize, 1), tab.proxy.asked("CONNECT asks.test", Proxy.password));
    try tab.proxy.expectKeptFromSites();
}

test "a password that the proxy took is kept for it: another host, a worker, a frame and a WebSocket need nobody to give it; one that it refused is not" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try testing.expectEqual(@as(usize, 2), try tab.navigateAnswering("https://asks.test/", &.{ "wrong", "p" }));
    // The client answers no more.
    try tab.expectEvaluate(ways ++ "read('https://a.asks.test/read')", "200 one read");
    try tab.expectEvaluate("new Promise((done) => { const w = new Worker(URL.createObjectURL(new Blob([\"fetch('https://b.asks.test/read').then((r) => r.text(), String).then(postMessage)\"]))); w.onmessage = (e) => done(e.data); })", "read");
    try tab.expectEvaluate("new Promise((done) => { const f = document.createElement('iframe'); f.src = 'https://c.asks.test/'; f.onload = () => done('loaded'); document.body.append(f); })", "loaded");
    try tab.expectEvaluate("socket('wss://d.asks.test/socket')", "hello");
    // Each had it in its first CONNECT.
    for ([_][]const u8{ "a", "b", "c", "d" }) |host| {
        errdefer std.debug.print("{s}.asks.test\n", .{host});
        var line: [32]u8 = undefined;
        const connect = try std.fmt.bufPrint(&line, "CONNECT {s}.asks.test", .{host});
        try testing.expectEqual(@as(usize, 1), tab.proxy.asked(connect, Proxy.password));
        try testing.expectEqual(@as(usize, 1), tab.proxy.asked(connect, ""));
    }
    try tab.proxy.expectKeptFromSites();
}

test "the 407 of a proxy is the response for an http: URL" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.expectNavigate("http://asks.test/", "");
    try tab.expectEvaluate("document.title", "of the proxy");
    try tab.expectNavigate("http://site.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
}
