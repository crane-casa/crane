//! A muted error over CDP (GitHub #770): what a script of another origin,
//! loaded without CORS, throws tells the page nothing (HTML "report an
//! exception" step 4), and tells a DevTools client all of it (step 7) -
//! Blink's ExecutionContext::DispatchErrorEvent fires a sanitized event and
//! hands MainThreadDebugger::ExceptionThrown the original. V8's inspector
//! then leaves `exception` out for a script that is not shared cross-origin
//! and puts the detailed message in the text (v8-console-message.cc
//! V8ConsoleMessage::reportToFrontend). Crane's Runtime.exceptionThrown for a
//! muted first run said "Script error." and named no script.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");

/// The other origin (another port): its script throws as it runs, and again
/// from the timer it leaves behind.
const script_body = "setTimeout(() => { throw new Error('secret of its timer'); }, 0);\nthrow new Error('secret of its run');";

test "a no-CORS script's exceptions: Runtime.exceptionThrown has their message, script and place, the page's error events nothing" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const page_site = try replay.Site.start(allocator);
    defer page_site.stop();
    const other_site = try replay.Site.start(allocator);
    defer other_site.stop();
    other_site.script = script_body;
    const fx = try replay.Fixture.start(allocator);
    defer fx.stop();
    const rec = &fx.rec;

    const auto = try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", "");
    _ = try rec.result(auto);
    const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
    const session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
    defer allocator.free(session);
    _ = try rec.result(try rec.send("Runtime.enable", "{}", session));

    var url_buffer: [96]u8 = undefined;
    var params_buffer: [512]u8 = undefined;
    const start = rec.log.items.len;
    _ = try rec.result(try rec.send("Page.navigate", try std.fmt.bufPrint(&params_buffer, "{{\"url\":\"{s}\"}}", .{try page_site.url(&url_buffer, "/frame.html")}), session));
    const script_url = try other_site.url(&url_buffer, "/script.js");
    _ = try rec.result(try rec.send("Runtime.evaluate", try std.fmt.bufPrint(&params_buffer,
        \\{{"expression":"globalThis.seen = []; addEventListener('error', (e) => seen.push([e.message, e.filename, e.lineno, String(e.error)].join('|'))); const script = document.createElement('script'); script.src = '{s}'; document.head.append(script);"}}
    , .{script_url}), session));
    const first = try rec.awaitEvent("Runtime.exceptionThrown", session, start, &.{});
    const second = try rec.awaitEvent("Runtime.exceptionThrown", session, first + 1, &.{});
    try expectOriginal(rec.at(first), "Uncaught Error: secret of its run", script_url, 1);
    try expectOriginal(rec.at(second), "Uncaught Error: secret of its timer", script_url, 0);

    const seen = try rec.result(try rec.send("Runtime.evaluate", "{\"expression\":\"seen.join(' and ')\"}", session));
    try testing.expectEqualStrings("Script error.||0|null and Script error.||0|null", cdp.stringAt(seen, "result.value") orelse "(none)");
}

/// `event`'s details: `text`, the script at `url`, `line` (0-based), and no
/// exception value.
fn expectOriginal(event: std.json.Value, text: []const u8, url: []const u8, line: i64) !void {
    const details = cdp.at(event, "params.exceptionDetails") orelse return error.NoDetails;
    try testing.expectEqualStrings(text, cdp.stringAt(details, "text") orelse "(none)");
    try testing.expectEqualStrings(url, cdp.stringAt(details, "url") orelse "(none)");
    try testing.expectEqual(line, (cdp.at(details, "lineNumber") orelse return error.NoLine).integer);
    try testing.expect(cdp.at(details, "exception") == null);
}
