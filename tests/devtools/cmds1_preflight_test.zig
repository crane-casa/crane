//! A CORS preflight is a request of its own to a client: it is told of it, holds it and may answer it for the server (GitHub #1305).
//! Playwright answers the preflight of every request that a page's route takes, by the headers that it was told. Chrome 160's events:
//! wpt-results/lanes/cmds1/evidence/playwright/preflight-chrome160.txt, preflight2-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const held_requests = @import("cmds1_held.zig");
const Client = held_requests.Client;
const Header = held_requests.Header;
const Held = held_requests.Held;

const cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: x-mine\r\nAccess-Control-Allow-Methods: PUT\r\nAccess-Control-Max-Age: 600\r\n";
const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title>", "" },
    .{ "/x", "the server's", cors },
    .{ "/w.js", "onmessage = async e => { try { const r = await fetch(e.data, { method: 'PUT' }); postMessage(await r.text()); } catch (x) { postMessage(String(x)); } }", "" },
};
const at_request: Client = .{ .pages = &pages, .holds = &.{.{ .urlPattern = "*/x*" }} };

/// A request to the other origin that asks first.
fn put(c: *Client, query: []const u8) ![]const u8 {
    return c.tab.format("fetch('{s}/x?{s}', {{ method: 'PUT', headers: {{ 'x-mine': '1' }} }}).then(r => r.text()).catch(String)", .{ c.other, query });
}

/// What the client was told since `from` of the requests to `/x`, on the fixture's session: a line for each event, a request by the name P (the
/// preflight) or M (the page's own).
fn heard(c: *Client, from: usize) ![]const u8 {
    const arena = c.arena();
    var out: std.ArrayList(u8) = .empty;
    var preflight: []const u8 = "";
    for (c.fx.rec.log.items[from..]) |message| {
        if (cdp.stringAt(message.value, "params.initiator.type")) |by| if (std.mem.eql(u8, by, "preflight")) {
            preflight = cdp.stringAt(message.value, "params.requestId").?;
        };
    }
    for (c.fx.rec.log.items[from..]) |message| {
        const method = cdp.stringAt(message.value, "method") orelse continue;
        if (!std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", c.tab.session)) continue;
        const paused = std.mem.eql(u8, method, "Fetch.requestPaused");
        if (!paused and !std.mem.startsWith(u8, method, "Network.")) continue;
        const id = cdp.stringAt(message.value, if (paused) "params.networkId" else "params.requestId") orelse continue;
        if (!isToX(c, from, id)) continue;
        if (out.items.len > 0) try out.append(arena, '\n');
        try out.print(arena, "{s} {s}", .{ if (std.mem.eql(u8, id, preflight)) "P" else "M", method[std.mem.indexOfScalar(u8, method, '.').? + 1 ..] });
        for ([_][]const u8{ "params.type", "params.errorText" }) |more| if (cdp.stringAt(message.value, more)) |text| try out.print(arena, " {s}", .{text});
    }
    return out.items;
}

/// Whether the request `id` goes to `/x`: a page's icon is asked for whenever the browser comes to it.
fn isToX(c: *Client, from: usize, id: []const u8) bool {
    const sent = c.fx.rec.eventIndex("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.requestId", .equals = id }}) orelse return false;
    return std.mem.indexOf(u8, cdp.stringAt(c.fx.rec.at(sent), "params.request.url").?, "/x") != null;
}

/// Read what the client is told until the page's own request has ended.
fn ended(c: *Client, from: usize, how: []const u8) !void {
    const sent = try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.request.method", .equals = "PUT" }});
    const id = cdp.stringAt(c.fx.rec.at(sent), "params.requestId").?;
    _ = try c.fx.rec.awaitEvent(how, c.tab.session, from, &.{.{ .path = "params.requestId", .equals = id }});
}

/// The answer that Playwright gives a preflight: it allows what it was told.
fn allow(held: Held) !void {
    const asked = held.headers.object;
    try held.answer(204, &.{
        .{ .name = "Access-Control-Allow-Origin", .value = (asked.get("Origin") orelse return error.NoOrigin).string },
        .{ .name = "Access-Control-Allow-Methods", .value = (asked.get("Access-Control-Request-Method") orelse return error.NoMethod).string },
        .{ .name = "Access-Control-Allow-Headers", .value = (asked.get("Access-Control-Request-Headers") orelse return error.NoHeaders).string },
        .{ .name = "Access-Control-Max-Age", .value = "600" },
    }, "");
}

test "a client is told of a CORS preflight as of a request of its own, once for as long as its answer is kept" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c: Client = .{ .pages = &pages, .holds = &.{.{ .urlPattern = "*/no-such-page" }} };
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const from = c.fx.rec.log.items.len;
        try testing.expectEqualStrings("the server's", try c.tab.says(try put(&c, "1")));
        try ended(&c, from, "Network.loadingFinished");
        try testing.expectEqualStrings(
            \\M requestWillBeSent Fetch
            \\P requestWillBeSent Other
            \\P requestWillBeSentExtraInfo
            \\P responseReceivedExtraInfo
            \\P responseReceived Preflight
            \\P loadingFinished
            \\M requestWillBeSentExtraInfo
            \\M responseReceivedExtraInfo
            \\M responseReceived Fetch
            \\M dataReceived
            \\M loadingFinished
        , try heard(&c, from));
        const main = cdp.at(c.fx.rec.at(try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.request.method", .equals = "PUT" }})), "params").?;
        const told = cdp.at(c.fx.rec.at(try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.request.method", .equals = "OPTIONS" }})), "params").?;
        const url = try c.tab.format("{s}/x?1", .{c.other});
        for ([_]Header{
            .{ .name = "initiator.type", .value = "preflight" },
            .{ .name = "initiator.requestId", .value = cdp.stringAt(main, "requestId").? },
            .{ .name = "initiator.url", .value = url },
            .{ .name = "request.url", .value = url },
            .{ .name = "documentURL", .value = url },
            .{ .name = "loaderId", .value = "" },
            .{ .name = "request.headers.Origin", .value = c.fx.origin },
            .{ .name = "request.headers.Access-Control-Request-Method", .value = "PUT" },
            .{ .name = "request.headers.Access-Control-Request-Headers", .value = "x-mine" },
            .{ .name = "request.headers.Accept", .value = "*/*" },
        }) |field| {
            errdefer std.debug.print("{s}\n", .{field.name});
            try testing.expectEqualStrings(field.value, cdp.stringAt(told, field.name) orelse return error.NotTold);
        }
        // It is no frame's: Playwright and Puppeteer count the requests of a frame.
        try testing.expectEqual(null, cdp.at(told, "frameId"));
        const again = c.fx.rec.log.items.len;
        try testing.expectEqualStrings("the server's", try c.tab.says(try put(&c, "1")));
        try ended(&c, again, "Network.loadingFinished");
        try testing.expect(std.mem.indexOf(u8, try heard(&c, again), "P ") == null);
    }
}

test "a client answers the preflight that it holds, and the request after it, and the server is asked for neither" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = at_request;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        testing.allocator.free(try c.fx.site.takeAsked(testing.allocator));
        const asked = try c.begin(try put(&c, "1"));
        const from = c.from;
        const preflight = try c.held();
        try testing.expectEqualStrings("OPTIONS", cdp.stringAt(preflight.paused, "request.method").?);
        // Playwright knows it by what the Network domain has told of it.
        const told = try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.initiator.type", .equals = "preflight" }});
        try testing.expectEqualStrings(cdp.stringAt(c.fx.rec.at(told), "params.requestId").?, cdp.stringAt(preflight.paused, "networkId").?);
        try allow(preflight);
        const main = try c.held();
        try testing.expectEqualStrings("PUT", cdp.stringAt(main.paused, "request.method").?);
        try testing.expect(!std.mem.eql(u8, main.id, preflight.id));
        try main.answer(200, &.{.{ .name = "Access-Control-Allow-Origin", .value = "*" }}, "the client's");
        try testing.expectEqualStrings("the client's", try c.tab.end(asked));
        try ended(&c, from, "Network.loadingFinished");
        try testing.expectEqualStrings(
            \\M requestWillBeSent Fetch
            \\P requestWillBeSent Other
            \\P requestPaused
            \\P responseReceived Preflight
            \\P loadingFinished
            \\M requestPaused
            \\M responseReceived Fetch
            \\M dataReceived
            \\M loadingFinished
        , try heard(&c, from));
        // What its client allowed holds for the page's next one.
        const again = try c.begin(try put(&c, "1"));
        const next = try c.held();
        try testing.expectEqualStrings("PUT", cdp.stringAt(next.paused, "request.method").?);
        try next.answer(200, &.{.{ .name = "Access-Control-Allow-Origin", .value = "*" }}, "the client's");
        try testing.expectEqualStrings("the client's", try c.tab.end(again));
        const reached = try c.fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(reached);
        try testing.expectEqualStrings("", reached);
    }
}

test "a preflight that its client refuses or fails ends the request that it was for" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = at_request;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        for (0..2) |i| {
            const asked = try c.begin(try put(&c, "1"));
            const from = c.from;
            const preflight = try c.held();
            if (i == 0) try preflight.answer(204, &.{}, "") else _ = try c.tab.ok("Fetch.failRequest", .{ .requestId = preflight.id, .errorReason = "NameNotResolved" });
            try testing.expectEqualStrings("TypeError: Failed to fetch", try c.tab.end(asked));
            try ended(&c, from, "Network.loadingFailed");
            try testing.expectEqualStrings(if (i == 0)
                \\M requestWillBeSent Fetch
                \\P requestWillBeSent Other
                \\P requestPaused
                \\P responseReceived Preflight
                \\P loadingFinished
                \\M loadingFailed Fetch net::ERR_FAILED
            else
                \\M requestWillBeSent Fetch
                \\P requestWillBeSent Other
                \\P requestPaused
                \\P loadingFailed Preflight net::ERR_NAME_NOT_RESOLVED
                \\M loadingFailed Fetch net::ERR_NAME_NOT_RESOLVED
            , try heard(&c, from));
        }
    }
}

test "a preflight that its client lets go reaches the server, held at its response and before a page that waits too" {
    const at_response: Client = .{ .pages = &pages, .holds = &.{.{ .urlPattern = "*/x*", .requestStage = "Response" }} };
    for ([_]Client{ at_request, at_response }) |client| for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = client;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const sync = try c.tab.format("(x => {{ x.open('PUT', '{s}/x?2', false); x.setRequestHeader('x-mine', '1'); x.send(); return x.responseText; }})(new XMLHttpRequest)", .{c.other});
        for ([_][]const u8{ try put(&c, "1"), sync }) |expression| {
            errdefer std.debug.print("{s}\n", .{expression});
            const asked = try c.begin(expression);
            for ([_][]const u8{ "OPTIONS", "PUT" }) |method| {
                const held = try c.held();
                try testing.expectEqualStrings(method, cdp.stringAt(held.paused, "request.method").?);
                try testing.expectEqual(c.holds[0].requestStage != null, cdp.at(held.paused, "responseStatusCode") != null);
                try held.letGo(null);
            }
            try testing.expectEqualStrings("the server's", try c.tab.end(asked));
        }
    };
}

test "a preflight of a page's worker waits for the page's client, who is told of it" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = at_request;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        const asked = try c.begin(try c.tab.format("new Promise(done => {{ const w = new Worker('/w.js'); w.onmessage = e => done(e.data); w.postMessage('{s}/x?1'); }})", .{c.other}));
        const from = c.from;
        const preflight = try c.held();
        try testing.expectEqualStrings("OPTIONS", cdp.stringAt(preflight.paused, "request.method").?);
        try testing.expectEqualStrings("PUT", cdp.stringAt(preflight.paused, "request.headers.Access-Control-Request-Method").?);
        const id = cdp.stringAt(preflight.paused, "networkId").?;
        const told = try c.fx.rec.awaitEvent("Network.requestWillBeSent", c.tab.session, from, &.{.{ .path = "params.initiator.type", .equals = "preflight" }});
        try testing.expectEqualStrings(id, cdp.stringAt(c.fx.rec.at(told), "params.requestId").?);
        try preflight.letGo(null);
        const main = try c.held();
        try testing.expectEqualStrings("PUT", cdp.stringAt(main.paused, "request.method").?);
        try main.letGo(null);
        try testing.expectEqualStrings("the server's", try c.tab.end(asked));
        for ([_][]const u8{ "Network.requestWillBeSentExtraInfo", "Network.responseReceivedExtraInfo", "Network.responseReceived", "Network.loadingFinished" }) |method| {
            _ = try c.fx.rec.awaitEvent(method, c.tab.session, from, &.{.{ .path = "params.requestId", .equals = id }});
        }
    }
}

test "a request that its page gives up while its preflight waits ends both, and the client may no longer answer" {
    for (held_requests.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var c = at_request;
        c.fx.own_processes = in_own_process;
        try c.start();
        defer c.stop();
        try c.tab.run("window.stop_it = new AbortController");
        const asked = try c.begin(try c.tab.format("fetch('{s}/x?1', {{ method: 'PUT', signal: stop_it.signal }}).catch(e => e.name)", .{c.other}));
        const from = c.from;
        const preflight = try c.held();
        try c.tab.run("stop_it.abort()");
        try testing.expectEqualStrings("AbortError", try c.tab.end(asked));
        try ended(&c, from, "Network.loadingFailed");
        try testing.expectEqualStrings(
            \\M requestWillBeSent Fetch
            \\P requestWillBeSent Other
            \\P requestPaused
            \\P loadingFailed Preflight net::ERR_ABORTED
            \\M loadingFailed Fetch net::ERR_ABORTED
        , try heard(&c, from));
        try c.tab.refused("Fetch.continueRequest", .{ .requestId = preflight.id }, -32602, "Invalid InterceptionId.");
    }
}
