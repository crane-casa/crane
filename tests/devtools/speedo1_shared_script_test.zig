//! A script that V8 has compiled once for several pages (GitHub #1973), and a client that opens the debugger on one of them, later: it
//! hears of the script in each page that ran it, in that page's own context, and a breakpoint of one page's session stops that page.
//!
//! V8 keeps with a script the contexts that it ran in (src/debug/debug.cc RecordScriptContext, for each of its instances), and has no
//! table of compiled texts while a debugger is open (UpdateState): what is asked here is of scripts that ran before.
//!
//! And whose pages share a script: those of one origin below one site. The script's number says it, since a text that is compiled anew
//! is another script.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const page_ways = @import("page_ways.zig");

/// Pages in processes of their own have no script in common, and the number of one says nothing of another's.
fn sharesNothing() bool {
    return page_ways.ofFixtures() == .processes;
}

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script src=/lib.js></script>", "" },
    .{ "/from", "<!doctype html><title>from</title><script>document.write(`<script src=http://127.0.0.1:${location.port}/lib.js><` + '/script>')</script>", "" },
    .{ "/below", "<!doctype html><title>below</title><script>document.write(`<iframe src=http://a.localhost:${location.port}/from></iframe>`)</script>", "" },
    .{ "/lib.js", "globalThis.answer = (n) => {\n  return n * 7;\n};", "" },
};

/// What `tab`'s debugger hears of the script, opened now: its id. The context is one of the page's own.
fn scriptOf(tab: Tab) ![]const u8 {
    const from = tab.fx.rec.log.items.len;
    _ = try tab.ok("Runtime.enable", .{});
    _ = try tab.ok("Debugger.enable", .{});
    const url = try tab.format("{s}/lib.js", .{tab.fx.origin});
    const told = tab.fx.rec.at(try tab.hears("Debugger.scriptParsed", from, &.{.{ .path = "params.url", .equals = url }}));
    const context = cdp.at(told, "params.executionContextId").?.integer;
    const answer = try tab.ok("Runtime.evaluate", .{ .expression = "answer(6)", .contextId = context, .returnByValue = true });
    try testing.expectEqual(42, cdp.at(answer, "result.value").?.integer);
    return cdp.stringAt(told, "params.scriptId").?;
}

test "a debugger opened later hears of a script in each page that ran it, whichever compiled it" {
    if (sharesNothing()) return error.SkipZigTest;
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const first: Tab = .first(&fx);
    try first.go("/page");
    // The second page finds it compiled, and so does the page that comes after it there.
    const second = try first.beside("/page");
    try second.go("/page");

    const here = try scriptOf(second);
    const there = try scriptOf(first);
    // One script for both: the test would say nothing if each had its own.
    try testing.expectEqualStrings(here, there);

    const set = try second.ok("Debugger.setBreakpointByUrl", .{ .url = try second.format("{s}/lib.js", .{fx.origin}), .lineNumber = 1 });
    try testing.expectEqual(1, cdp.at(set, "locations").?.array.items.len);
    const from = fx.rec.log.items.len;
    const asked = try second.begin("answer(2)");
    _ = try second.hears("Debugger.paused", from, &.{});
    _ = try second.ok("Debugger.resume", .{});
    _ = try fx.rec.awaitResponse(asked);
}

/// `path` of the site at `host`.
fn at(tab: Tab, host: []const u8, path: []const u8) ![]const u8 {
    return tab.format("http://{s}:{s}{s}", .{ host, tab.fx.origin[std.mem.lastIndexOfScalar(u8, tab.fx.origin, ':').? + 1 ..], path });
}

test "a script is compiled anew for a page of another origin, and for one of the same below another site" {
    if (sharesNothing()) return error.SkipZigTest;
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const one: Tab = .first(&fx);
    try one.go(try at(one, "a.localhost", "/from"));
    var tabs: [5]Tab = undefined;
    for (&tabs, [_][]const u8{ "a.localhost", "b.localhost", "shop.a.localhost", "a.localhost", "b.localhost" }, [_][]const u8{ "/from", "/from", "/from", "/below", "/below" }) |*tab, host, path| {
        tab.* = try one.beside("/page");
        try tab.go(try at(one, host, path));
    }
    // (Not before all of them have run: V8 shares nothing while a debugger is open.)
    const first = try scriptOf(one);
    var ids: [5][]const u8 = undefined;
    for (&ids, tabs) |*id, tab| id.* = try scriptOf(tab);
    errdefer std.debug.print("the first page's: {s}; then {s}, {s}, {s}, {s}, {s}\n", .{ first, ids[0], ids[1], ids[2], ids[3], ids[4] });
    // The page of the same origin, and that origin's frame below itself.
    try testing.expectEqualStrings(first, ids[0]);
    try testing.expectEqualStrings(first, ids[3]);
    // Another site's, another origin's of the same site, and that origin's frame below another site.
    for ([_]usize{ 1, 2, 4 }) |i| {
        try testing.expect(!std.mem.eql(u8, first, ids[i]));
        for (ids, 0..) |other, j| if (j != i) try testing.expect(!std.mem.eql(u8, other, ids[i]));
    }
}
