//! A mouse that leaves the page (GitHub #2381): with its button down the page hears of its moves and of its release still, at the root element; a selection and a slider go on and end there. The page heard the
//! press and nothing else, and the button counted as down until the next press. Without a button what it was over hears that it has left.
//!
//! Chrome 160.0.8195.19, Firefox 162.0.2 and Safari 27.3 tell the page the same, by a mouse of their own window's in the last two (evidence: out.mjs, ffmouse.py, out.swift in
//! wpt-results/lanes/cmds1/t65-client/evidence/).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><style>body { margin: 0; font: 16px/20px monospace } div { width: 200px; height: 100px }</style><div id=box></div><div id=words>some text of this page</div>" ++
        "<input id=slider type=range min=0 max=100 value=50 style='display: block; margin: 0'><div id=under></div><script>const heard = []; for (const type of ['pointerdown', 'pointermove', 'pointerup', 'mousedown', 'mousemove', 'mouseup', 'mouseout', 'mouseleave', 'click'])" ++
        "addEventListener(type, (e) => heard.push(type + ':' + (e.target.id || e.target.localName) + '@' + e.clientX + ',' + e.clientY + '/' + e.buttons), true);" ++
        "const told = () => heard.splice(0).join(' ');</script>", "" },
};

fn mouse(page: Tab, kind: []const u8, x: f64, y: f64, buttons: i64) !void {
    const is_move = std.mem.eql(u8, kind, "mouseMoved");
    _ = try page.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = x, .y = y, .button = if (is_move and buttons == 0) "none" else "left", .buttons = buttons, .clickCount = @as(i64, if (is_move) 0 else 1) });
}

test "a mouse past the edge of the page is heard while its button is down, and has left the page when it is not" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        try mouse(page, "mouseMoved", 50, 50, 0);
        try mouse(page, "mousePressed", 50, 50, 1);
        _ = try page.says("told()");
        try mouse(page, "mouseMoved", -30, 50, 1);
        try mouse(page, "mouseMoved", 9000, 9000, 1);
        try mouse(page, "mouseReleased", 9000, 9000, 0);
        try page.expect("mouseout:box@-30,50/1 mouseleave:box@-30,50/1 mouseleave:body@-30,50/1 pointermove:html@-30,50/1 mousemove:html@-30,50/1 " ++
            "pointermove:html@9000,9000/1 mousemove:html@9000,9000/1 pointerup:html@9000,9000/0 mouseup:html@9000,9000/0 click:html@9000,9000/0", "told()");
        // The button is up, whatever the page is told then.
        try mouse(page, "mouseMoved", 50, 50, 0);
        try page.expect("mouseout:html@50,50/0 pointermove:box@50,50/0 mousemove:box@50,50/0", "told()");
        try page.expect("true", "String(box.matches(':hover'))");
        // Nothing is down: the page is left, once.
        try mouse(page, "mouseMoved", -30, 50, 0);
        try mouse(page, "mouseMoved", -40, 50, 0);
        try page.expect("mouseout:box@-30,50/0 mouseleave:box@-30,50/0 mouseleave:body@-30,50/0 mouseleave:html@-30,50/0", "told()");
        try page.expect("false", "String(box.matches(':hover'))");
        // A selection that is drawn past the last line, and a slider past its end.
        try mouse(page, "mouseMoved", 1, 110, 0);
        try mouse(page, "mousePressed", 1, 110, 1);
        try mouse(page, "mouseMoved", 9000, 9000, 1);
        try mouse(page, "mouseReleased", 9000, 9000, 0);
        try page.expect("some text of this page", "String(getSelection()).trim()");
        const at = try page.says("(({ x, y, width, height }) => String(x + width / 2) + ' ' + (y + height / 2))(slider.getBoundingClientRect())");
        var parts = std.mem.splitScalar(u8, at, ' ');
        const x = try std.fmt.parseFloat(f64, parts.next().?);
        const y = try std.fmt.parseFloat(f64, parts.next().?);
        try mouse(page, "mouseMoved", x, y, 0);
        try mouse(page, "mousePressed", x, y, 1);
        try mouse(page, "mouseMoved", -300, y, 1);
        try page.expect("0", "slider.value");
        try mouse(page, "mouseReleased", -300, y, 0);
        try mouse(page, "mouseMoved", x, y, 0);
        try page.expect("0", "slider.value");
    }
}
