//! A ResizeObserver's loop and a DevTools client (GitHub #1338): the page hears an `error` event for the sizes that it was not told of in this
//! frame, as in every browser, and the client nothing: no script threw it. Crane sent Runtime.exceptionThrown with the value undefined for
//! each, which Puppeteer and Playwright raise as an error of the page. Chrome 160 sends nothing (MainThreadDebugger::ExceptionThrown asks for
//! the world of the script that threw, and LocalFrameView's event has none).
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const platform = @import("platform");
const events = @import("page_events.zig");

/// Two rounds of the loop: the callback makes the box that it was called for larger, twice. When the page has heard of both, it throws.
const page =
    \\<!doctype html><title>loop</title><div id=box style="width: 10px; height: 10px"></div><script>
    \\globalThis.seen = []; let turns = 0;
    \\addEventListener('error', e => { seen.push(e.message + ' ' + e.error); if (seen.length === 2) setTimeout(() => { throw new Error('thrown'); }); });
    \\new ResizeObserver(() => { if (turns++ < 2) box.style.width = 20 + turns + 'px'; }).observe(box);
    \\</script>
;

test "a ResizeObserver's loop is an error event at the window, and nothing for a client" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var f: events.Fixture = .{};
    try f.start(.{}, &.{.{ "/", page, "" }});
    defer f.stop();
    try f.enable();
    const start = f.rec.log.items.len;
    try f.navigate("/");
    // The first that a client is told of is the one that a script threw, and there is no other.
    const thrown = f.rec.at(try f.rec.awaitEvent("Runtime.exceptionThrown", f.session, start, &.{}));
    try testing.expectEqualStrings("Error: thrown", std.mem.sliceTo(cdp.stringAt(thrown, "params.exceptionDetails.exception.description") orelse "an error without a value", '\n'));
    const loop = "ResizeObserver loop completed with undelivered notifications. null";
    try testing.expectEqualStrings(loop ++ " | " ++ loop ++ " | Error: thrown Error: thrown", try f.evaluate("seen.join(' | ')"));
    try testing.expectEqual(1, f.rec.countEvents("Runtime.exceptionThrown", f.session, start, &.{}));
}
