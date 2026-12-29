//! A client's click, key and touch reach a page that has the event loop for itself (GitHub #1538): one whose `scheduler.postTask()` tasks of
//! priority "user-blocking" each schedule the next. Input goes in front of such tasks (Prioritized Task Scheduling 4.1.3: "lower than input"),
//! but a client's command was a task of its own first, behind them, and never got there: the page heard nothing, and the client no answer.
//!
//! Chrome 160 answers within a few milliseconds, and the page hears each. Firefox and Safari have not these commands.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const PagesIn = @import("page_ways.zig").Way;
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{
    "/page",
    \\<!doctype html><title>page</title>
    \\<style>body { margin: 0; height: 600px }</style>
    \\<script>
    \\  heard = []; runs = 0; stopped = false;
    \\  const go = () => { runs++; if (!stopped) scheduler.postTask(go, { priority: 'user-blocking' }); };
    \\  for (const name of ['mousedown', 'mouseup', 'keydown', 'touchstart']) addEventListener(name, () => heard.push(name));
    \\  onkeyup = () => stopped = true;
    \\</script>
    ,
    "",
}};

test "a page of endless user-blocking tasks hears what a client presses, and the client is answered" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try hears(pages_in);
    }
}

fn hears(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok("Emulation.setTouchEmulationEnabled", .{ .enabled = true });
    try page.run("go()");
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try page.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 5, .y = 5, .button = "left", .clickCount = 1 });
    _ = try page.ok("Input.dispatchTouchEvent", .{ .type = "touchStart", .touchPoints = &[_]struct { x: f64, y: f64 }{.{ .x = 5, .y = 5 }} });
    _ = try page.ok("Input.dispatchTouchEvent", .{ .type = "touchEnd", .touchPoints = &[_]struct { x: f64, y: f64 }{} });
    for ([_][]const u8{ "keyDown", "keyUp" }) |kind| _ = try page.ok("Input.dispatchKeyEvent", .{ .type = kind, .key = "a", .code = "KeyA" });
    // (A tap is a click too.) The key let go ends it.
    try page.expect("mousedown mouseup touchstart mousedown mouseup keydown true", "heard.join(' ') + ' ' + (runs > 1)");
}
