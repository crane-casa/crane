//! A client's click and its Enter key on a button inside a link (GitHub #2511), where a script's `click()` is in tests/html/web1_click_way_test.zig.
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const page =
    \\<!doctype html><title>link</title><style>body { margin: 0 } a, form { display: block; height: 40px } button { width: 100px; height: 30px; display: block; margin: 0 }</style><body>
    \\<a href="#one"><button id=one>one</button></a>
    \\<form onsubmit="event.preventDefault(); said.push('submitted')"><a href="#two"><button id=two>two</button></a></form>
    \\<a href="#three"><button id=three popovertarget=pop>three</button></a>
    \\<a href="#four"><button id=four onclick="event.preventDefault()">four</button></a>
    \\<div popover id=pop>p</div>
    \\<script>globalThis.said = []; globalThis.now = () => { const out = [...said.splice(0), ...(pop.matches(':popover-open') ? ['popover'] : []), location.hash || 'here'].join(' '); pop.hidePopover(); history.replaceState(null, '', '/page'); return out; };</script>
;

test "a client's click and the Enter key on a button in a link follow the link where the button does nothing (GitHub #2511)" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{.{ "/page", page, "" }});
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");
    for ([_]struct { []const u8, i64, []const u8 }{ .{ "one", 15, "#one" }, .{ "two", 55, "submitted here" }, .{ "three", 95, "popover #three" }, .{ "four", 135, "here" } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 50, .y = row[1], .button = "left", .clickCount = 1 });
        try testing.expectEqualStrings(row[2], try tab.says("now()"));
        try tab.run(try tab.format("document.getElementById('{s}').focus()", .{row[0]}));
        for ([_][]const u8{ "keyDown", "keyUp" }) |kind| _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = kind, .key = "Enter", .code = "Enter", .windowsVirtualKeyCode = 13, .text = if (kind[3] == 'D') @as(?[]const u8, "\r") else null });
        try testing.expectEqualStrings(row[2], try tab.says("now()"));
    }
}
