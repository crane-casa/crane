//! Lane evt657 round 9 (GitHub #657): a listener called below script opens no
//! Long Animation Frames entry point, and the dispatch knows it before it
//! asks for one.
//!
//! "Record timing info for event listener" is "create script entry point",
//! whose step 7 returns when the document's frame has a pending script: the
//! script that is running. One look at the agent's list of those scripts says
//! so (dom.script_timing `isNested`), where every listener call built the
//! entry point's inputs and made two calls to learn it - 131 instructions of
//! the 3,280 a listener call takes in the published dispatch row.
//!
//! What an entry point that does open records is
//! tests/html/evt657_r3_loaf_test.zig's to pin.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;

const page_url = "http://evt657-r9.test/page.html";

const page_source =
    \\<!doctype html><body><script>
    \\globalThis.n = 0;
    \\const listener = document.body.appendChild(document.createElement('div'));
    \\const handler = document.body.appendChild(document.createElement('div'));
    \\for (let i = 0; i < 3; i++) listener.addEventListener('ping', () => { n++; });
    \\handler.onclick = () => { n++; };
    \\const dispatch = (times) => {
    \\  for (let i = 0; i < times; i++) {
    \\    listener.dispatchEvent(new Event('ping'));
    \\    handler.dispatchEvent(new Event('click'));
    \\  }
    \\};
    \\</script>
;

fn expectNumber(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "evt657 r9: listeners and event handlers a script calls ask for no timing entry point; ones a task calls open one" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_source, .{ .base_url = page_url });
    try loop_settle.settle(browser);

    // A timer's script calls 40 listeners: they are part of it.
    var before = DispatchCounts.read(browser.scope, .listener_entry_points);
    try expectNumber(browser, "n = 0; setTimeout(() => dispatch(10), 0); String(n)", "0");
    try loop_settle.settle(browser);
    try expectNumber(browser, "String(n)", "40");
    if (builtin.mode == .debug) try testing.expectEqual(before, DispatchCounts.read(browser.scope, .listener_entry_points));

    // A message's task calls its listener with no script below it: it opens
    // the task's entry point, and what it calls is part of that one.
    before = DispatchCounts.read(browser.scope, .listener_entry_points);
    try expectNumber(browser,
        \\n = 0;
        \\const channel = new MessageChannel();
        \\channel.port2.addEventListener('message', () => dispatch(10));
        \\channel.port2.start();
        \\channel.port1.postMessage('go');
        \\String(n)
    , "0");
    try loop_settle.settle(browser);
    try expectNumber(browser, "String(n)", "40");
    if (builtin.mode == .debug) try testing.expectEqual(before + 1, DispatchCounts.read(browser.scope, .listener_entry_points));
}
