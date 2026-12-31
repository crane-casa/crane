//! A client reads a response as it comes: `Network.streamResourceContent` answers with what has come, and each `Network.dataReceived` from then on has its bytes (GitHub #1558). Puppeteer's `response.stream()` is made
//! of it. As in Chrome 160.0.8195.19, its refusals too (evidence: stream.mjs); Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>const get = () => { globalThis.got = fetch('/words').then((r) => r.text(), String).catch(String); return 0; };</script>", "" },
    .{ "/worker.js", "const get = () => { globalThis.got = fetch('/words').then((r) => r.text(), String).catch(String); return 0; };", "" },
    // "one " and "two ", each when the test says so.
    .{ "/words", "one two ", "Content-Type: text/plain\r\n" },
};

const finished = "Request with the provided ID has already finished loading";

/// The page, or a dedicated worker of its.
fn target(page: Tab, is_worker: bool) !Tab {
    if (!is_worker) return page;
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    try page.run("globalThis.w = new Worker('/worker.js'); 0");
    const told = page.fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "worker" }}));
    return .{ .fx = page.fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
}

/// `tab` asks for the words, and has the first of them; the request.
fn begun(tab: Tab, cut: bool) ![]const u8 {
    tab.fx.site.holdHalf("/words", cut);
    _ = try tab.ok("Network.enable", .{});
    const from = tab.fx.rec.log.items.len;
    try tab.expect("0", "String(get())");
    const came = try tab.hears("Network.dataReceived", from, &.{});
    try testing.expectEqual(null, cdp.at(tab.fx.rec.at(came), "params.data"));
    return cdp.stringAt(tab.fx.rec.at(came), "params.requestId").?;
}

test "what has come of a body is told, and the rest as it comes" {
    for (events.forms) |in_processes| for ([_]bool{ false, true }) |is_worker| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab = try target(try Tab.first(&fx).opened("/page", null), is_worker);
        // Who does not ask is told as before.
        const other = if (is_worker) null else try tab.another();
        if (other) |quiet| _ = try quiet.ok("Network.enable", .{});
        const id = try begun(tab, false);
        const from = fx.rec.log.items.len;
        const answer = try tab.ok("Network.streamResourceContent", .{ .requestId = id });
        try testing.expectEqualStrings("b25lIA==", cdp.stringAt(answer, "bufferedData").?);
        fx.site.letGo();
        const more = try tab.hears("Network.dataReceived", from, &.{.{ .path = "params.requestId", .equals = id }});
        try testing.expectEqualStrings("dHdvIA==", cdp.stringAt(fx.rec.at(more), "params.data").?);
        if (other) |quiet| try testing.expectEqual(null, cdp.at(fx.rec.at(try quiet.hears("Network.dataReceived", from, &.{})), "params.data"));
        _ = try tab.hears("Network.loadingFinished", from, &.{.{ .path = "params.requestId", .equals = id }});
        try tab.expect("one two ", "got");
        try testing.expectEqualStrings("one two ", cdp.stringAt(try tab.ok("Network.getResponseBody", .{ .requestId = id }), "body").?);
        try tab.refused("Network.streamResourceContent", .{ .requestId = id }, -32000, finished);
        try tab.refused("Network.streamResourceContent", .{ .requestId = "nothing" }, -32000, "Request with the provided ID does not exists");
    };
}

test "a body that breaks off ends with a failure, and cannot be asked for then" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = try Tab.first(&fx).opened("/page", null);
    const id = try begun(tab, true);
    const from = fx.rec.log.items.len;
    _ = try tab.ok("Network.streamResourceContent", .{ .requestId = id });
    fx.site.letGo();
    _ = try tab.hears("Network.loadingFailed", from, &.{.{ .path = "params.requestId", .equals = id }});
    try tab.refused("Network.streamResourceContent", .{ .requestId = id }, -32000, finished);
}
