//! What a client says of the debugger while its tab navigates is held, and goes to the new page when that is there (held_commands.zig), which
//! may stand at a breakpoint by then: each of the commands finds the page as the one before it left it (GitHub #1940). They were handled all in
//! the same stop.
//!
//! What each comes to and where the page stops is Chrome 160's. Firefox and Safari have no DevTools protocol of their own to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/stands", "<!doctype html><title>stands</title><script>\ndebugger;\na = 1;\na = 2;\na = 3;\na = 4;\n</script>", "" },
};

const running = "Can only perform operation while paused.";

const Case = struct {
    /// What the client sends while the tab navigates; `Runtime.evaluate` asks for `a`.
    sends: []const []const u8,
    /// What each comes to: `ok`, or the words of its error.
    said: []const []const u8,
    /// The lines that the page stops at.
    stops: []const i64,
};

const cases = [_]Case{
    .{ .sends = &.{ "Debugger.disable", "Debugger.stepOver", "Debugger.stepInto", "Debugger.stepOut" }, .said = &.{ "ok", running, running, running }, .stops = &.{1} },
    .{ .sends = &.{ "Debugger.stepOver", "Debugger.disable", "Debugger.stepOver", "Runtime.evaluate" }, .said = &.{ "ok", "ok", running, "ok" }, .stops = &.{ 1, 2 } },
    .{ .sends = &.{ "Debugger.stepOver", "Debugger.stepOver", "Runtime.evaluate" }, .said = &.{ "ok", "ok", "ok" }, .stops = &.{ 1, 2, 3 } },
    .{ .sends = &.{ "Debugger.disable", "Debugger.enable", "Debugger.stepOver" }, .said = &.{ "ok", "ok", running }, .stops = &.{1} },
};

test "what a client says of the debugger while its tab navigates finds the new page as each before it left it" {
    for (cases) |case| {
        errdefer std.debug.print("{f}\n", .{std.json.fmt(case.sends, .{})});
        var fx: events.Fixture = .{};
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        _ = try page.ok("Debugger.enable", .{});
        _ = try page.ok("Fetch.enable", .{});
        const from = fx.rec.log.items.len;
        const going = try page.tell("Page.navigate", .{ .url = try page.format("{s}/stands", .{fx.origin}) });
        const asked = fx.rec.at(try page.hears("Fetch.requestPaused", from, &.{}));
        var ids: [4]i64 = undefined;
        for (case.sends, ids[0..case.sends.len]) |method, *id| id.* = if (std.mem.eql(u8, method, "Runtime.evaluate")) try page.tell(method, .{ .expression = "a" }) else try page.tell(method, .{});
        _ = try page.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(asked, "params.requestId").? });
        _ = try page.answerAt(going);
        for (case.said, ids[0..case.sends.len], case.sends) |want, id, method| {
            errdefer std.debug.print("{s}\n", .{method});
            const answer = fx.rec.at(try page.answerAt(id));
            try testing.expectEqualStrings(want, cdp.stringAt(answer, "error.message") orelse "ok");
        }
        // It goes on to its end, wherever it stands.
        _ = try page.ask("Debugger.disable", .{});
        _ = try page.ok("Runtime.evaluate", .{ .expression = "a" });
        var stops: std.ArrayList(i64) = .empty;
        defer stops.deinit(testing.allocator);
        for (fx.rec.log.items[from..], from..) |_, at| {
            const told = fx.rec.at(at);
            if (std.mem.eql(u8, cdp.stringAt(told, "method") orelse continue, "Debugger.paused")) try stops.append(testing.allocator, cdp.at(told, "params.callFrames").?.array.items[0].object.get("location").?.object.get("lineNumber").?.integer);
        }
        try testing.expectEqualSlices(i64, case.stops, stops.items);
    }
}
