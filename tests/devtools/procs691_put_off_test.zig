//! What a page put off with fetchLater() is sent when the page crashes, as when it goes in any other way, in one process and with a process
//! for each page (GitHub #691, #2237): once, with the cookies that there are by then, and behind its CORS preflight where it needs one. So is
//! a request that outlives its page and still waits for its preflight.
//!
//! Chrome 160 sends each of them, a put-off one a quarter of a second after the crash. Firefox 162 and Safari 27.3 have no fetchLater().
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/get", "", "" },
    .{ "/post", "", "" },
    .{ "/taken", "", "" },
    .{ "/gone", "", "" },
};
const elsewhere = [_]events.Page{
    .{ "/allowed", "", "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: content-type\r\n" },
    .{ "/refused", "", "" },
};

/// How a page goes. The first two are a client's word for a crash.
const Way = enum {
    asked_to,
    by_its_address,
    /// The system ends its process.
    killed,
    /// Its client closes the tab.
    closed,
    /// The same, and a script of it has no end.
    closed_in_a_script,
};

fn goes(tab: Tab, way: Way) !void {
    const from = tab.fx.rec.log.items.len;
    switch (way) {
        .asked_to => _ = try tab.tell("Page.crash", .{}),
        .by_its_address => _ = try tab.tell("Page.navigate", .{ .url = "chrome://crash" }),
        .killed => if (comptime platform.capabilities.page_processes != .unsupported) platform.killPageProcess(try tab.fx.processOf(tab.target)),
        .closed, .closed_in_a_script => {
            if (way == .closed_in_a_script) _ = try tab.tell("Runtime.evaluate", .{ .expression = "while (true);" });
            _ = try Tab.browser(tab.fx).ok("Target.closeTarget", .{ .targetId = tab.target });
            return;
        },
    }
    _ = try tab.hears("Inspector.targetCrashed", from, &.{});
}

/// Of the lines of `asked`, those that have `word`.
fn count(asked: []const u8, word: []const u8) usize {
    var found: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, asked, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, word) != null) found += 1;
    }
    return found;
}

test "what a page put off is sent as it crashes, is killed or closed in the middle of a script: once, with the cookies of then, and not what it took back or has sent" {
    for (events.forms) |own_processes| for (std.enums.values(Way)) |way| {
        // (With one process that is every page's end.)
        if (way == .killed and !own_processes) continue;
        errdefer std.debug.print("{t}, {s}\n", .{ way, if (own_processes) "a process for each page" else "one process" });
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        fx.site.tells = &.{"Cookie"};
        const first: Tab = .first(&fx);
        const tab = try first.opened("/page", null);
        _ = try tab.ok("Inspector.enable", .{});
        try testing.expectEqualStrings("false,false,false,false", try tab.says(
            \\(() => { document.cookie = 'a=1'; const stop = new AbortController();
            \\  const all = [fetchLater('/get'), fetchLater('/taken', { signal: stop.signal }), fetchLater('/gone', { activateAfter: 0 }), fetchLater('/post', { method: 'POST', body: 'the body' })];
            \\  stop.abort(); document.cookie = 'a=2'; return all.map(one => one.activated).join(); })()
        ));
        try testing.expect(fx.site.awaitAsked("/gone"));
        try goes(tab, way);
        try testing.expect(fx.site.awaitAsked("/get"));
        try testing.expect(fx.site.awaitAsked("/post"));
        // A page more, and the browser goes on; whatever was sent too often has come by then, as a rule.
        const next = try first.opened("/next", null);
        try testing.expectEqualStrings("next", try next.says("document.title"));
        const asked = try fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        errdefer std.debug.print("{s}", .{asked});
        for ([_]struct { []const u8, usize }{ .{ "/get GET Cookie: a=2", 1 }, .{ "/post POST Cookie: a=2 the body", 1 }, .{ "/gone GET Cookie: a=2", 1 }, .{ "/get", 1 }, .{ "/post", 1 }, .{ "/gone", 1 }, .{ "/taken", 0 } }) |line| {
            const word, const times = line;
            errdefer std.debug.print("not {d} of {s}\n", .{ times, word });
            try testing.expectEqual(times, count(asked, word));
        }
    };
}

test "what a page put off for another origin goes out behind its preflight when the page has crashed, and not where that refuses it" {
    // (In one process nobody is there after a crash who hears the preflight's answer.)
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var fx: events.Fixture = .{ .own_processes = true };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const other = try events.Site.start(testing.allocator, &elsewhere);
    defer other.stop();
    other.tells = &.{ "Origin", "Access-Control-Request-Method", "Access-Control-Request-Headers", "Content-Type" };
    const first: Tab = .first(&fx);
    const tab = try first.opened("/page", null);
    _ = try tab.ok("Inspector.enable", .{});
    try testing.expectEqualStrings("false,false", try tab.says(try tab.format(
        \\['/refused', '/allowed'].map(path => fetchLater('http://127.0.0.1:{d}' + path, {{ method: 'POST', headers: {{ 'Content-Type': 'application/json' }}, body: '{{}}' }}).activated).join()
    , .{other.listener.port()})));
    try goes(tab, .asked_to);
    try testing.expect(other.awaitAsked("/refused"));
    const sent = try tab.format("/allowed POST Origin: {s} Content-Type: application/json {{}}", .{fx.origin});
    try testing.expect(other.awaitLine(sent));
    const asked = try other.takeAsked(testing.allocator);
    defer testing.allocator.free(asked);
    errdefer std.debug.print("{s}", .{asked});
    for ([_][]const u8{ "/refused", "/allowed" }) |path| {
        const preflight = try tab.format("{s} OPTIONS Origin: {s} Access-Control-Request-Method: POST Access-Control-Request-Headers: content-type", .{ path, fx.origin });
        try testing.expectEqual(1, count(asked, preflight));
    }
    try testing.expectEqual(1, count(asked, sent));
    try testing.expectEqual(3, count(asked, "/"));
}

test "a request that outlives its page is sent when that is closed, or crashes, before its preflight is answered, and the preflight is the same" {
    // (One process gives it a second, if its page is closed and does not crash.)
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for ([_]Way{ .asked_to, .killed, .closed }) |way| {
        errdefer std.debug.print("{t}\n", .{way});
        var fx: events.Fixture = .{ .own_processes = true };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const other = try events.Site.start(testing.allocator, &elsewhere);
        defer other.stop();
        other.tells = &.{"Content-Type"};
        const first: Tab = .first(&fx);
        _ = try Tab.browser(&fx).ok("Target.setDiscoverTargets", .{ .discover = true });
        for ([_][]const u8{ "/refused", "/allowed" }) |path| {
            other.hold(path);
            const from = fx.rec.log.items.len;
            const its = try first.opened("/page", null);
            _ = try its.ok("Inspector.enable", .{});
            try its.run(try its.format("fetch('http://127.0.0.1:{d}{s}', {{ method: 'POST', keepalive: true, headers: {{ 'Content-Type': 'application/json' }}, body: '{{}}' }})", .{ other.listener.port(), path }));
            try testing.expect(other.awaitAsked(path));
            try goes(its, way);
            if (way == .closed) _ = try Tab.browser(&fx).hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = its.target }});
            other.letGo();
        }
        try testing.expect(other.awaitLine("/allowed POST Content-Type: application/json {}"));
        const asked = try other.takeAsked(testing.allocator);
        defer testing.allocator.free(asked);
        errdefer std.debug.print("{s}", .{asked});
        for ([_]struct { []const u8, usize }{ .{ "/refused OPTIONS", 1 }, .{ "/refused POST", 0 }, .{ "/allowed OPTIONS", 1 }, .{ "/allowed POST", 1 } }) |line| {
            try testing.expectEqual(line[1], count(asked, line[0]));
        }
    }
}
