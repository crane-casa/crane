//! What a client is told of a request's body, of response headers that come more than once, of an EventSource, of a navigation that
//! brings no document and of a request that it fails itself (GitHub #1311, #1314, #1312, #1316). Asked of Chrome 160:
//! wpt-results/lanes/cmds1/evidence/playwright/netdetails-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const held_requests = @import("cmds1_held.zig");
const Client = held_requests.Client;

const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title><a id=a href=/nothing>nothing</a>", "" },
    .{ "/x", "x", "" },
    .{ "/three", "three", "Name-A: v1\r\nName-A: v2\r\nname-a: v3\r\nSet-Cookie: c=1\r\nSet-Cookie: d=2\r\n" },
    .{ "/messages", "id: 7\nevent: mine\ndata: one\ndata: two\n\ndata: three\n\n", "Content-Type: text/event-stream\r\n" },
    .{ "/nothing", events.nothing, "" },
};
const client: Client = .{ .pages = &pages, .holds = &.{.{ .urlPattern = "*/no-such-page" }} };

/// What `method` says of the request that `script` makes for `path`.
fn told(c: *Client, method: []const u8, path: []const u8) !std.json.Value {
    const url = try c.tab.format("{s}{s}", .{ c.fx.origin, path });
    const at = try c.fx.rec.awaitEvent(method, c.tab.session, c.from, &.{.{ .path = if (std.mem.eql(u8, method, "Network.responseReceived")) "params.response.url" else "params.request.url", .equals = url }});
    return cdp.at(c.fx.rec.at(at), "params").?;
}

test "the body of a request is told as it begins, and to the client that asks for it later" {
    var c = client;
    try c.start();
    defer c.stop();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "document.body.innerHTML = '<form method=post action=/x><input name=q value=1></form>'; document.forms[0].submit()", "q=1" },
        .{ "document.body.innerHTML = '<form method=post action=/x enctype=text/plain><input name=q value=1></form>'; document.forms[0].submit()", "q=1\r\n" },
        .{ "{ const x = new XMLHttpRequest; x.open('POST', '/x'); x.send('sent') }", "sent" },
        .{ "{ const x = new XMLHttpRequest; x.open('POST', '/x'); x.send(new Blob(['a ', 'blob'])) }", "a blob" },
        .{ "navigator.sendBeacon('/x', 'beacon')", "beacon" },
        .{ "fetch('/x', { method: 'POST', body: new Blob(['blob']) })", "blob" },
        .{ "fetch('/x', { method: 'POST', body: '' })", "" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try c.tab.go("/p");
        c.from = c.fx.rec.log.items.len;
        try c.tab.run(case[0]);
        const sent = try told(&c, "Network.requestWillBeSent", "/x");
        try testing.expect(cdp.at(sent, "request.hasPostData").?.bool);
        // One that is empty is an entry of nothing, and no text.
        if (case[1].len > 0) try testing.expectEqualStrings(case[1], cdp.stringAt(sent, "request.postData") orelse return error.NoPostData) else try testing.expectEqual(null, cdp.at(sent, "request.postData"));
        const entries = (cdp.at(sent, "request.postDataEntries") orelse return error.NoEntries).array.items;
        var bytes: [32]u8 = undefined;
        const encoded = cdp.stringAt(entries[0], "bytes").?;
        const length = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
        try std.base64.standard.Decoder.decode(bytes[0..length], encoded);
        try testing.expectEqualStrings(case[1], bytes[0..length]);
        const kept = try c.tab.ok("Network.getRequestPostData", .{ .requestId = cdp.stringAt(sent, "requestId").? });
        try testing.expectEqualStrings(case[1], cdp.stringAt(kept, "postData").?);
    }
}

test "a body that is longer than what is kept of a resource is there, and its bytes are not told" {
    var c = client;
    try c.start();
    defer c.stop();
    _ = try c.tab.ok("Network.enable", .{ .maxResourceBufferSize = 10 });
    for ([_][]const u8{ "0123456789", "0123456789a" }) |body| {
        errdefer std.debug.print("{s}\n", .{body});
        c.from = c.fx.rec.log.items.len;
        try c.tab.run(try c.tab.format("fetch('/x', {{ method: 'POST', body: '{s}' }})", .{body}));
        const sent = try told(&c, "Network.requestWillBeSent", "/x");
        const whole: ?[]const u8 = if (body.len > 10) null else body;
        try testing.expect(cdp.at(sent, "request.hasPostData").?.bool);
        try testing.expectEqualDeep(whole, cdp.stringAt(sent, "request.postData"));
        try testing.expectEqual(whole == null, cdp.at(sent, "request.postDataEntries") == null);
        const kept = try c.tab.ask("Network.getRequestPostData", .{ .requestId = cdp.stringAt(sent, "requestId").? });
        try testing.expectEqualDeep(whole, cdp.stringAt(kept, "result.postData"));
    }
}

test "the values of a response header that comes more than once are one list; its cookies are a line each" {
    var c = client;
    try c.start();
    defer c.stop();
    for ([_][]const u8{ "fetch('/three')", "location.href = '/three'" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        c.from = c.fx.rec.log.items.len;
        try c.tab.run(script);
        const received = try told(&c, "Network.responseReceived", "/three");
        const headers = cdp.at(received, "response.headers").?.object;
        try testing.expectEqualStrings("v1, v2, v3", headers.get("Name-A").?.string);
        // (No page's process has them, as in Chrome: the browser's says them, below.)
        if (c.fx.inProcesses()) try testing.expectEqual(null, headers.get("Set-Cookie")) else try testing.expectEqualStrings("c=1\nd=2", headers.get("Set-Cookie").?.string);
        const raw = try c.fx.rec.awaitEvent("Network.responseReceivedExtraInfo", c.tab.session, c.from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(received, "requestId").? }});
        try testing.expectEqualStrings("v1\nv2", cdp.stringAt(c.fx.rec.at(raw), "params.headers.Name-A").?);
        try testing.expectEqualStrings("c=1\nd=2", cdp.stringAt(c.fx.rec.at(raw), "params.headers.Set-Cookie").?);
    }
}

test "an EventSource is told as one, and each message that it receives" {
    var c = client;
    try c.start();
    defer c.stop();
    c.from = c.fx.rec.log.items.len;
    try testing.expectEqualStrings("7 one\ntwo", try c.tab.says("new Promise(done => { window.es = new EventSource('/messages'); es.addEventListener('mine', e => done(e.lastEventId + ' ' + e.data)); })"));
    const sent = try told(&c, "Network.requestWillBeSent", "/messages");
    const id = cdp.stringAt(sent, "requestId").?;
    try testing.expectEqualStrings("EventSource", cdp.stringAt(sent, "type").?);
    try testing.expectEqualStrings("EventSource", cdp.stringAt(try told(&c, "Network.responseReceived", "/messages"), "type").?);
    for ([_][3][]const u8{ .{ "mine", "7", "one\ntwo" }, .{ "message", "7", "three" } }) |message| {
        const at = try c.fx.rec.awaitEvent("Network.eventSourceMessageReceived", c.tab.session, c.from, &.{.{ .path = "params.requestId", .equals = id }});
        c.from = at + 1;
        for ([_][]const u8{ "params.eventName", "params.eventId", "params.data" }, message) |field, expected| try testing.expectEqualStrings(expected, cdp.stringAt(c.fx.rec.at(at), field).?);
    }
    try c.tab.run("es.close()");
}

test "a navigation that brings no document ends as one that was given up" {
    var c = client;
    try c.start();
    defer c.stop();
    const go = try c.tab.format("{{\"url\":\"{s}/nothing\"}}", .{c.fx.origin});
    for (0..2) |i| {
        c.from = c.fx.rec.log.items.len;
        if (i == 0) try c.tab.run("a.click()") else _ = try c.fx.rec.awaitResponse(try c.fx.rec.send("Page.navigate", go, c.tab.session));
        const received = try told(&c, "Network.responseReceived", "/nothing");
        const id = cdp.stringAt(received, "requestId").?;
        const failed = cdp.at(c.fx.rec.at(try c.fx.rec.awaitEvent("Network.loadingFailed", c.tab.session, c.from, &.{.{ .path = "params.requestId", .equals = id }})), "params").?;
        try testing.expectEqualStrings("net::ERR_ABORTED", cdp.stringAt(failed, "errorText").?);
        try testing.expectEqualStrings("Document", cdp.stringAt(failed, "type").?);
        try testing.expect(cdp.at(failed, "canceled").?.bool);
        try testing.expectEqual(null, c.fx.rec.eventIndex("Network.loadingFinished", c.tab.session, c.from, &.{.{ .path = "params.requestId", .equals = id }}));
        try testing.expectEqualStrings("/p", try c.tab.says("location.pathname"));
    }
}

test "a request that its client fails has failed for the reason that the client gave" {
    var c = client;
    try c.start();
    defer c.stop();
    _ = try c.tab.ok("Fetch.enable", .{ .patterns = @as([]const held_requests.Pattern, &.{.{ .urlPattern = "*/x" }}) });
    const cases = [_][2][]const u8{
        .{ "Failed", "net::ERR_FAILED" },
        .{ "Aborted", "net::ERR_ABORTED" },
        .{ "TimedOut", "net::ERR_TIMED_OUT" },
        .{ "AccessDenied", "net::ERR_ACCESS_DENIED" },
        .{ "ConnectionClosed", "net::ERR_CONNECTION_CLOSED" },
        .{ "ConnectionReset", "net::ERR_CONNECTION_RESET" },
        .{ "ConnectionRefused", "net::ERR_CONNECTION_REFUSED" },
        .{ "ConnectionAborted", "net::ERR_CONNECTION_ABORTED" },
        .{ "ConnectionFailed", "net::ERR_CONNECTION_FAILED" },
        .{ "NameNotResolved", "net::ERR_NAME_NOT_RESOLVED" },
        .{ "InternetDisconnected", "net::ERR_INTERNET_DISCONNECTED" },
        .{ "AddressUnreachable", "net::ERR_ADDRESS_UNREACHABLE" },
        .{ "BlockedByClient", "net::ERR_BLOCKED_BY_CLIENT.Inspector" },
        .{ "BlockedByResponse", "net::ERR_BLOCKED_BY_RESPONSE" },
    };
    // A fetch, and a request that its page waits for.
    for ([_][]const u8{ "fetch('/x').catch(e => e.name)", "(x => { x.open('GET', '/x', false); try { x.send(); } catch (e) { return e.name; } })(new XMLHttpRequest)" }, [_][]const u8{ "TypeError", "NetworkError" }) |expression, thrown| for (cases) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ expression, case[0] });
        const asked = try c.begin(expression);
        const from = c.from;
        const held = try c.held();
        _ = try c.tab.ok("Fetch.failRequest", .{ .requestId = held.id, .errorReason = case[0] });
        try testing.expectEqualStrings(thrown, try c.tab.end(asked));
        const failed = try c.fx.rec.awaitEvent("Network.loadingFailed", c.tab.session, from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(held.paused, "networkId").? }});
        try testing.expectEqualStrings(case[1], cdp.stringAt(c.fx.rec.at(failed), "params.errorText").?);
    };
    // A document's: the client's own navigation says why.
    const url = try c.tab.format("{{\"url\":\"{s}/x\"}}", .{c.fx.origin});
    c.from = c.fx.rec.log.items.len;
    const asked = try c.fx.rec.send("Page.navigate", url, c.tab.session);
    _ = try c.tab.ok("Fetch.failRequest", .{ .requestId = (try c.held()).id, .errorReason = "Failed" });
    try testing.expectEqualStrings("net::ERR_FAILED", cdp.stringAt(c.fx.rec.at(try c.fx.rec.awaitResponse(asked)), "result.errorText") orelse return error.NoErrorText);
}
