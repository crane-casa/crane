//! The head of a response as it came over the wire, told to a client of the network's (Network.responseReceivedExtraInfo `headersText`; GitHub #2206): Playwright
//! takes its length from `encodedDataLength` of the finished load, and has the size of the body. Chrome 160 tells it of each response that came over HTTP/1.
//!
//! - Fixed: nobody told it, and a body was as much larger as its head was.
//! - In one process, and with a process for each page: the page's never has a cookie that comes, and the browser's tells the head with it.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Check = @import("cdpr_replay.zig").Check;
const Tab = @import("cmds1_tabs.zig").Tab;

const script = "onmessage = () => fetch('/text').then(r => r.text()).then(postMessage)";
// (A name twice, a value past ASCII, and one with room around it.)
const more = "Set-Cookie: a=1\r\nX-One: 1\r\nx-one:  2 \r\nX-Letter: \xe9\r\nSet-Cookie: b=2\r\n";
const more_said = "Set-Cookie: a=1\r\nX-One: 1\r\nx-one:  2 \r\nX-Letter: \u{e9}\r\nSet-Cookie: b=2\r\n";
const asks = events.status_line ++ "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"r\"\r\n";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", more },
    .{ "/text", "twelve bytes", more },
    .{ "/empty", "", "" },
    .{ "/gone", "", "Location: /text\r\n" },
    .{ "/closed", "no", asks },
    .{ "/worker.js", script, "" },
};
const all_ways = @import("page_ways.zig").ways;

/// The head that the site sends (page_events.zig `Site.answer`), as a client reads it.
fn headOf(tab: Tab, status: []const u8, length: usize, its_more: []const u8) ![]const u8 {
    return tab.format("HTTP/1.1 {s}\r\nContent-Type: text/html\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n", .{ status, length, its_more });
}

/// The responses that `tab` hears of since `from`, each with the head it came with and all of its bytes.
fn expectLoads(tab: Tab, from: usize, paths: []const []const u8, heads: []const []const u8, bodies: []const usize) !void {
    var at = from;
    for (paths, heads, bodies) |path, head, body| {
        errdefer std.debug.print("{s}\n", .{path});
        const url = try tab.format("{s}{s}", .{ tab.fx.origin, path });
        const response = tab.fx.rec.at(try tab.hears("Network.responseReceived", at, &.{.{ .path = "params.response.url", .equals = url }}));
        const id: []const Check = &.{.{ .path = "params.requestId", .equals = cdp.stringAt(response, "params.requestId").? }};
        // (The head may come before the response or after it, and a redirect's has the same id.)
        var extra = try tab.hears("Network.responseReceivedExtraInfo", at, id);
        if (cdp.at(tab.fx.rec.at(extra), "params.statusCode").?.integer == 302) extra = try tab.hears("Network.responseReceivedExtraInfo", extra + 1, id);
        try testing.expectEqualStrings(head, cdp.stringAt(tab.fx.rec.at(extra), "params.headersText") orelse return error.NoText);
        const over = try tab.hears("Network.loadingFinished", at, id);
        const units = std.unicode.calcWtf16LeLen(head) catch unreachable;
        const total = cdp.at(tab.fx.rec.at(over), "params.encodedDataLength").?;
        try testing.expectEqual(@as(f64, @floatFromInt(units + body)), if (total == .integer) @as(f64, @floatFromInt(total.integer)) else total.float);
        at = from;
    }
}

test "a client is told the head of each response as it came, and it is what the load has beside its body" {
    for (all_ways) |way| {
        errdefer std.debug.print("pages in {t}\n", .{way});
        var fx: events.Fixture = .{ .own_processes = way == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        _ = try tab.ok("Network.enable", .{});
        var from = fx.rec.log.items.len;
        try tab.go("/page");
        try expectLoads(tab, from, &.{"/page"}, &.{try headOf(tab, "200 OK", pages[0][1].len, more_said)}, &.{pages[0][1].len});

        from = fx.rec.log.items.len;
        try tab.expect("0", "fetch('/empty').then(r => r.text()).then(t => String(t.length))");
        try expectLoads(tab, from, &.{"/empty"}, &.{try headOf(tab, "200 OK", 0, "")}, &.{0});

        // A redirect's own, and that of where it leads.
        from = fx.rec.log.items.len;
        try tab.expect("twelve bytes", "fetch('/gone').then(r => r.text())");
        const gone = fx.rec.at(try tab.hears("Network.responseReceivedExtraInfo", from, &.{.{ .path = "params.statusCode", .equals = "302" }}));
        try testing.expectEqualStrings(try headOf(tab, "302 Found", 0, "Location: /text\r\n"), cdp.stringAt(gone, "params.headersText") orelse return error.NoText);
        try expectLoads(tab, from, &.{"/text"}, &.{try headOf(tab, "200 OK", 12, more_said)}, &.{12});

        // One that asks for a password, of which a client hears when nobody gives it.
        from = fx.rec.log.items.len;
        try tab.expect("401", "fetch('/closed').then(r => r.text().then(() => String(r.status)))");
        try expectLoads(tab, from, &.{"/closed"}, &.{try headOf(tab, "401 Unauthorized", 2, asks)}, &.{2});

        // What did not come over the network had none.
        from = fx.rec.log.items.len;
        try tab.expect("x", "fetch('data:,x').then(r => r.text())");
        const data = fx.rec.at(try tab.hears("Network.responseReceived", from, &.{.{ .path = "params.response.url", .equals = "data:,x" }}));
        const its: []const Check = &.{.{ .path = "params.requestId", .equals = cdp.stringAt(data, "params.requestId").? }};
        _ = try tab.hears("Network.loadingFinished", from, its);
        try testing.expectEqual(null, fx.rec.eventIndex("Network.responseReceivedExtraInfo", tab.session, from, its));
    }
}

test "the head of a response that a dedicated worker asked for is told to its page's client" {
    for (all_ways) |way| {
        errdefer std.debug.print("pages in {t}\n", .{way});
        var fx: events.Fixture = .{ .own_processes = way == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        _ = try tab.ok("Network.enable", .{});
        _ = try tab.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
        var from = fx.rec.log.items.len;
        try tab.run("w = new Worker('/worker.js'); told = new Promise(r => { w.onmessage = e => r(e.data); w.postMessage(1) })");
        const attached = fx.rec.at(try tab.hears("Target.attachedToTarget", from, &.{}));
        const worker: Tab = .{ .fx = &fx, .target = "", .session = cdp.stringAt(attached, "params.sessionId").? };
        _ = try worker.ok("Network.enable", .{});
        from = fx.rec.log.items.len;
        _ = try worker.ok("Runtime.runIfWaitingForDebugger", .{});
        try tab.expect("twelve bytes", "told");
        const fetched = fx.rec.at(try worker.hears("Network.responseReceived", from, &.{.{ .path = "params.type", .equals = "Fetch" }}));
        const extra = fx.rec.at(try tab.hears("Network.responseReceivedExtraInfo", from, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(fetched, "params.requestId").? }}));
        try testing.expectEqualStrings(try headOf(tab, "200 OK", 12, more_said), cdp.stringAt(extra, "params.headersText") orelse return error.NoText);
    }
}
