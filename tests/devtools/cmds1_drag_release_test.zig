//! The release of the mouse that ends a drag is no move of it: the target hears no `dragover` for it (GitHub #1561). Chrome 160.0.8195.19, asked with the same commands: dragstart, dragenter, dragover, drop, dragend
//! (evidence: drag2.mjs); Firefox and Safari have no such protocol, and Firefox 162 tells a script of Playwright's the same.
//!
//! A drag that rests tells `dragover` every 350 ms (HTML 6.11.5, "give or take 200"), which a slow machine may come to here: so two that follow each other sooner than that are what is asked for.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><style>body { margin: 0 } div { height: 100px }</style><div id=source draggable=true>source</div><div id=target>target</div><div id=other>other</div><script>" ++
    "const heard = [], overs = []; for (const type of ['dragstart', 'dragenter', 'dragover', 'drop', 'dragend']) addEventListener(type, (e) => { if (type === 'dragover') { overs.push(e.timeStamp); e.preventDefault(); }" ++
    "if (heard.at(-1) !== type) heard.push(type); });" ++
    "const told = () => heard.join(' ') + (overs.some((time, i) => i > 0 && time - overs[i - 1] < 150) ? ', a dragover too many' : '');</script>", "" }};

fn mouse(page: Tab, kind: []const u8, y: f64, buttons: i64) !void {
    const is_move = std.mem.eql(u8, kind, "mouseMoved");
    _ = try page.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 50, .y = y, .button = if (is_move and buttons == 0) "none" else "left", .buttons = buttons, .clickCount = @as(i64, if (is_move) 0 else 1) });
}

test "a drag of one move and a release tells its target of one dragover" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        try mouse(page, "mouseMoved", 50, 0);
        try mouse(page, "mousePressed", 50, 1);
        try mouse(page, "mouseMoved", 150, 1);
        try mouse(page, "mouseReleased", 150, 0);
        try page.expect("dragstart dragenter dragover drop dragend", "told()");
        // One that is let go of where the pointer has not been is brought there first.
        try page.run("heard.length = overs.length = 0");
        try mouse(page, "mouseMoved", 50, 0);
        try mouse(page, "mousePressed", 50, 1);
        try mouse(page, "mouseMoved", 150, 1);
        try mouse(page, "mouseReleased", 250, 0);
        try page.expect("dragstart dragenter dragover dragenter dragover drop dragend", "told().replace(', a dragover too many', '')");
    }
}
