//! A client that holds requests is asked about every one, one that the HTTP cache has the answer to as well (GitHub #2318): it may
//! change it, answer it itself, or see what the cache gives. Chrome asks its client before it looks into the cache
//! (wpt-results/lanes/cmds1/t62-asked/evidence/offline.txt, "fetch, in the cache"). Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const own = "\"responseCode\":200,\"body\":\"b3du\"";
const kept = "{\"type\":\"string\",\"value\":\"200 kept\"}";
const ours = "{\"type\":\"string\",\"value\":\"200 own\"}";

const text = "(async (r) => r.status + ' ' + await r.text())";
const sync = "(() => { const x = new XMLHttpRequest(); x.open('GET', '/cached.txt', false); x.send(); return x.status + ' ' + x.responseText; })()";

fn enable(fx: *Fixture, stage: []const u8) !void {
    var params: [128]u8 = undefined;
    try fx.ok("Fetch.enable", try std.fmt.bufPrint(&params, "{{\"patterns\":[{{\"urlPattern\":\"*/cached.txt*\",\"requestStage\":\"{s}\"}}]}}", .{stage}), fx.page_session);
}

/// The page asks for it, by a fetch or by a request that blocks it.
fn asks(fx: *Fixture, blocks: bool) !void {
    fx.allocator.free(try fx.evaluate(if (blocks) "window.got = new Promise((f) => setTimeout(() => f(" ++ sync ++ "))); 0" else "window.got = fetch('/cached.txt').then(" ++ text ++ ", (x) => x.name); 0"));
}

/// The client is asked, with `status` at the response stage, and says `command`.
fn asked(fx: *Fixture, status: ?i64, command: []const u8, more: []const u8) !void {
    const paused = try fx.awaitEvent("Fetch.requestPaused", fx.page_session, null);
    defer paused.deinit();
    try testing.expectEqual(status, if (cdp.at(paused.value, "params.responseStatusCode")) |code| code.integer else null);
    var params: [256]u8 = undefined;
    try fx.ok(command, try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"{s}{s}}}", .{ cdp.stringAt(paused.value, "params.requestId").?, if (more.len > 0) "," else "", more }), fx.page_session);
}

test "a client is asked about a request that the HTTP cache has the answer to, at both stages, and what it lets go has that answer" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try fx.expectEvaluate("fetch('/cached.txt').then(" ++ text ++ ")", kept);
    try testing.expectEqual(@as(usize, 1), fx.site.countOf("/cached.txt"));
    for ([_]bool{ false, true }) |blocks| {
        try enable(&fx, "Request");
        try asks(&fx, blocks);
        try asked(&fx, null, "Fetch.continueRequest", "");
        try fx.expectEvaluate("got", kept);
        try asks(&fx, blocks);
        try asked(&fx, null, "Fetch.fulfillRequest", own);
        try fx.expectEvaluate("got", ours);

        try enable(&fx, "Response");
        try asks(&fx, blocks);
        try asked(&fx, 200, "Fetch.continueRequest", "");
        try fx.expectEvaluate("got", kept);
        try asks(&fx, blocks);
        try asked(&fx, 200, "Fetch.fulfillRequest", own);
        try fx.expectEvaluate("got", ours);
        // The site was asked for none of them, and the cache has the answer still.
        try testing.expectEqual(@as(usize, 1), fx.site.countOf("/cached.txt"));
    }
}

test "a request that a client sends elsewhere, or gives up, has nothing of what the HTTP cache had for it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try fx.expectEvaluate("fetch('/cached.txt').then(" ++ text ++ ")", kept);
    try enable(&fx, "Request");
    try asks(&fx, false);
    var address: [96]u8 = undefined;
    var more: [128]u8 = undefined;
    try asked(&fx, null, "Fetch.continueRequest", try std.fmt.bufPrint(&more, "\"url\":\"{s}\"", .{try fx.url(&address, "/data.json?elsewhere")}));
    try fx.expectEvaluate("got", "{\"type\":\"string\",\"value\":\"200 {\\\"ok\\\":true}\"}");
    try testing.expectEqual(@as(usize, 1), fx.site.countOf("/data.json?elsewhere"));
    try asks(&fx, false);
    try asked(&fx, null, "Fetch.failRequest", "\"errorReason\":\"Failed\"");
    try fx.expectEvaluate("got", "{\"type\":\"string\",\"value\":\"TypeError\"}");
    // The page gives it up while the client has it.
    fx.allocator.free(try fx.evaluate("window.stops = new AbortController(); window.got = fetch('/cached.txt', { signal: stops.signal }).then(() => 'an answer', (x) => x.name); 0"));
    const paused = try fx.awaitEvent("Fetch.requestPaused", fx.page_session, null);
    defer paused.deinit();
    try fx.expectEvaluate("stops.abort(); got", "{\"type\":\"string\",\"value\":\"AbortError\"}");
}
