//! What a client hears of the connection that a response came over (GitHub #1302): the server's address and port, the connection, the bytes of the
//! head, and with the body's in the end, and when each part of it was over. What Chrome 160 says is in
//! wpt-results/lanes/cmds1/evidence/netmeta1302/chrome160.txt. (The certificate: tests/fetch/cmds1_certificate_test.zig.)

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const script = "postMessage('up'); onmessage = () => fetch('/text').then(r => r.text()).then(postMessage)";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/text", "twelve bytes", "" },
    .{ "/gone", "", "Location: /text\r\n" },
    .{ "/worker.js", script, "" },
    .{ "/fetches.js", "onmessage = e => fetch(e.data).then(r => r.text()).then(postMessage)", "" },
    .{ "/kept", "kept for a while", "Cache-Control: max-age=1000\r\n" },
    .{ "/to-kept", "", "Location: /kept\r\n" },
    .{ "/asked", "asked about each time", events.unchanged },
};

/// The bytes of the head that the site sends (page_events.zig `Site.answer`).
fn headOf(tab: Tab, status: []const u8, kind: []const u8, length: usize, more: []const u8) !f64 {
    return @floatFromInt((try tab.format("HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n", .{ status, kind, length, more })).len);
}

fn number(value: std.json.Value, path: []const u8) !f64 {
    return switch (cdp.at(value, path) orelse return error.NotTold) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => error.NoNumber,
    };
}

/// Not the page's icon, which may come between.
const fetched_one = [_]@import("cdpr_replay.zig").Check{.{ .path = "params.type", .equals = "Fetch" }};

/// `response`, as an event has it, came over a new connection to the site, with a head of `head` bytes.
fn expectConnection(tab: Tab, response: std.json.Value, head: f64) !void {
    errdefer std.debug.print("{f}\n", .{std.json.fmt(response, .{})});
    try testing.expectEqualStrings("127.0.0.1", cdp.stringAt(response, "remoteIPAddress") orelse "none");
    try testing.expectEqual(@as(f64, @floatFromInt(tab.fx.site.listener.port())), try number(response, "remotePort"));
    try testing.expect(!cdp.at(response, "connectionReused").?.bool);
    try testing.expect(try number(response, "connectionId") > 0);
    try testing.expectEqual(head, try number(response, "encodedDataLength"));
    try testing.expectEqual(null, cdp.at(response, "securityDetails"));
    var last: f64 = 0;
    for ([_][]const u8{ "dnsStart", "dnsEnd", "connectStart", "connectEnd", "sendStart", "sendEnd", "receiveHeadersStart", "receiveHeadersEnd" }) |phase| {
        errdefer std.debug.print("{s} is before the phase before it\n", .{phase});
        const at = try number(response, try tab.format("timing.{s}", .{phase}));
        try testing.expect(at >= last);
        last = at;
    }
    for ([_][]const u8{ "proxyStart", "sslStart", "sslEnd", "workerStart" }) |phase| try testing.expectEqual(-1, try number(response, try tab.format("timing.{s}", .{phase})));
}

test "a client hears over which connection a response came, and how many bytes it was" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Network.enable", .{});
    var from = fx.rec.log.items.len;
    try tab.go("/page");
    const page = fx.rec.at(try tab.hears("Network.responseReceived", from, &.{.{ .path = "params.type", .equals = "Document" }}));
    const page_head = try headOf(tab, "200 OK", "text/html", pages[0][1].len, "");
    try expectConnection(tab, cdp.at(page, "params.response").?, page_head);
    const over = fx.rec.at(try tab.hears("Network.loadingFinished", from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(page, "params.requestId").? }}));
    try testing.expectEqual(page_head + @as(f64, @floatFromInt(pages[0][1].len)), try number(over, "params.encodedDataLength"));

    // A redirect, and where it leads.
    from = fx.rec.log.items.len;
    try tab.expect("twelve bytes", "fetch('/gone').then(r => r.text())");
    const next = fx.rec.at(try tab.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.redirectResponse.status", .equals = "302" }}));
    try expectConnection(tab, cdp.at(next, "params.redirectResponse").?, try headOf(tab, "302 Found", "text/html", 0, "Location: /text\r\n"));
    const text = fx.rec.at(try tab.hears("Network.responseReceived", from, &fetched_one));
    try expectConnection(tab, cdp.at(text, "params.response").?, try headOf(tab, "200 OK", "text/html", 12, ""));

    // No network, no connection.
    from = fx.rec.log.items.len;
    try tab.expect("x", "fetch('data:,x').then(r => r.text())");
    const data = cdp.at(fx.rec.at(try tab.hears("Network.responseReceived", from, &.{.{ .path = "params.response.url", .equals = "data:,x" }})), "params.response").?;
    for ([_][]const u8{ "remoteIPAddress", "remotePort", "timing", "securityDetails" }) |name| try testing.expectEqual(null, cdp.at(data, name));
    try testing.expectEqual(0, try number(data, "connectionId"));
}

test "a client of a worker hears over which connection its responses came" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    var from = fx.rec.log.items.len;
    _ = try tab.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
    try tab.run("w = new Worker('/worker.js'); told = new Promise(r => w.onmessage = e => e.data == 'up' ? w.postMessage(1) : r(e.data))");
    const attached = fx.rec.at(try tab.hears("Target.attachedToTarget", from, &.{}));
    const worker: Tab = .{ .fx = &fx, .target = "", .session = cdp.stringAt(attached, "params.sessionId").? };
    from = fx.rec.log.items.len;
    _ = try worker.ok("Network.enable", .{});
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    const own = fx.rec.at(try worker.hears("Network.responseReceived", from, &.{.{ .path = "params.type", .equals = "Script" }}));
    try expectConnection(tab, cdp.at(own, "params.response").?, try headOf(tab, "200 OK", "text/javascript", script.len, ""));
    try tab.expect("twelve bytes", "told");
    const fetched = fx.rec.at(try worker.hears("Network.responseReceived", from, &.{.{ .path = "params.type", .equals = "Fetch" }}));
    try expectConnection(tab, cdp.at(fetched, "params.response").?, try headOf(tab, "200 OK", "text/html", 12, ""));
}

/// What `who`, a page or a worker, is told of its request for `path`, whose answer the cache has: nobody sent it, and it came at a time.
/// (GitHub #1555: a HAR had no time for it, and its whole body as if it had come over the network again.)
fn expectKept(who: Tab, from: usize, path: []const u8) !void {
    const rec = &who.fx.rec;
    const url = [_]@import("cdpr_replay.zig").Check{.{ .path = "params.response.url", .equals = try who.format("{s}{s}", .{ who.fx.origin, path }) }};
    const received = rec.at(try who.hears("Network.responseReceived", from, &url));
    errdefer std.debug.print("{s}: {f}\n", .{ path, std.json.fmt(received, .{}) });
    const response = cdp.at(received, "params.response").?;
    try testing.expect(cdp.at(response, "fromDiskCache").?.bool);
    try testing.expectEqual(0, try number(response, "encodedDataLength"));
    try testing.expectEqual(0, try number(response, "connectionId"));
    for ([_][]const u8{ "proxyStart", "dnsStart", "dnsEnd", "connectStart", "connectEnd", "sslStart", "sslEnd", "workerStart" }) |phase| try testing.expectEqual(-1, try number(response, try who.format("timing.{s}", .{phase})));
    var last: f64 = 0;
    for ([_][]const u8{ "sendStart", "sendEnd", "receiveHeadersStart", "receiveHeadersEnd" }) |phase| {
        const at = try number(response, try who.format("timing.{s}", .{phase}));
        try testing.expect(at >= last);
        last = at;
    }
    // Between the two events, by the clock that they are told by.
    const id = [_]@import("cdpr_replay.zig").Check{.{ .path = "params.requestId", .equals = cdp.stringAt(received, "params.requestId").? }};
    var asked = rec.at(try who.hears("Network.requestWillBeSent", from, &id));
    var at = from;
    while (rec.eventIndex("Network.requestWillBeSent", who.session, at, &id)) |i| : (at = i + 1) asked = rec.at(i);
    try testing.expect(try number(response, "timing.requestTime") <= try number(asked, "params.timestamp"));
    try testing.expect(try number(response, "timing.requestTime") > try number(asked, "params.timestamp") - 60);
    try testing.expect(try number(response, "timing.requestTime") + last / std.time.ms_per_s <= try number(received, "params.timestamp"));
    try testing.expectEqual(0, try number(rec.at(try who.hears("Network.loadingFinished", from, &id)), "params.encodedDataLength"));
}

/// `who`'s request for "/asked": the cache has the body, and what came is the head of an answer that says so.
fn expectAsked(who: Tab, from: usize) !void {
    const received = who.fx.rec.at(try who.hears("Network.responseReceived", from, &fetched_one));
    const head: f64 = @floatFromInt(events.not_modified_head);
    try expectConnection(who, cdp.at(received, "params.response").?, head);
    const over = who.fx.rec.at(try who.hears("Network.loadingFinished", from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(received, "params.requestId").? }}));
    try testing.expectEqual(head, try number(over, "params.encodedDataLength"));
}

test "a response from the cache is told with its time, and as one that nobody was sent" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    // The cache has both from here on.
    for ([_][]const u8{ "/kept", "/asked" }) |path| try tab.run(try tab.format("fetch('{s}').then(r => r.text())", .{path}));
    try tab.expect("kept for a while", "fetch('/kept').then(r => r.text())");
    try tab.expect("asked about each time", "fetch('/asked').then(r => r.text())");
    _ = try tab.ok("Network.enable", .{});
    var from = fx.rec.log.items.len;
    try tab.expect("kept for a while", "fetch('/kept').then(r => r.text())");
    try expectKept(tab, from, "/kept");
    // The redirect's head came over the network, and is no part of what it led to.
    from = fx.rec.log.items.len;
    try tab.expect("kept for a while", "fetch('/to-kept').then(r => r.text())");
    try expectKept(tab, from, "/kept");
    from = fx.rec.log.items.len;
    try tab.expect("asked about each time", "fetch('/asked').then(r => r.text())");
    try expectAsked(tab, from);

    // A worker's.
    from = fx.rec.log.items.len;
    _ = try tab.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
    try tab.run("w = new Worker('/fetches.js'); ask = path => new Promise(r => { w.onmessage = e => r(e.data); w.postMessage(path); })");
    const attached = fx.rec.at(try tab.hears("Target.attachedToTarget", from, &.{}));
    const worker: Tab = .{ .fx = &fx, .target = "", .session = cdp.stringAt(attached, "params.sessionId").? };
    _ = try worker.ok("Network.enable", .{});
    _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
    for ([_][]const u8{ "/kept", "/to-kept" }) |path| {
        from = fx.rec.log.items.len;
        try tab.expect("kept for a while", try tab.format("ask('{s}')", .{path}));
        try expectKept(worker, from, "/kept");
    }
    from = fx.rec.log.items.len;
    try tab.expect("asked about each time", "ask('/asked')");
    try expectAsked(worker, from);
}
