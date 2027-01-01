//! A drag of a client's, by Input.dispatchMouseEvent, goes as one of a hand (html/web1_frame_drag_test.zig): a frame of another site that the button went
//! down in has the mouse until the release, wherever that is, with a process for each page too (GitHub #2591).
const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        "<!doctype html><title>page</title><style>body { margin: 0 } iframe { position: absolute; left: 100px; top: 100px; width: 200px; height: 200px; border: 0 }</style>" ++
            "<iframe id=f></iframe><script>const heard = []; for (const type of ['mousemove', 'mouseup']) addEventListener(type, event => heard.push('page ' + type));" ++
            "const ready = new Promise(done => f.onload = () => done('ready')); f.src = 'http://other.localhost:' + location.port + '/frame';" ++
            // What both heard, once the frame has answered.
            "const says = () => new Promise(done => { onmessage = (event) => done([event.data, ...heard.splice(0)].join('; ')); f.contentWindow.postMessage('say', '*'); });</script>",
        "",
    },
    .{
        "/frame",
        "<!doctype html><style>body { margin: 0 } #knob { width: 50px; height: 50px }</style><div id=knob></div><script>const heard = [];" ++
            "knob.onmousedown = () => { onmousemove = (event) => heard.push('move ' + event.clientX + ',' + event.clientY); onmouseup = (event) => { heard.push('up ' + event.clientX + ',' + event.clientY); onmousemove = null; }; };" ++
            "onmessage = (event) => event.source.postMessage(heard.splice(0).join('; '), '*');</script>",
        "",
    },
};

fn mouse(tab: Tab, kind: []const u8, x: u32, y: u32, buttons: u32) !void {
    _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = x, .y = y, .button = if (std.mem.eql(u8, kind, "mouseMoved")) "none" else "left", .buttons = buttons, .clickCount = 1 });
}

test "a client's drag out of a frame of another site is the frame's until the release" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        try tab.expect("ready", "ready");
        try mouse(tab, "mousePressed", 110, 110, 1);
        try mouse(tab, "mouseMoved", 380, 130, 1);
        try mouse(tab, "mouseMoved", 20, 20, 1);
        try mouse(tab, "mouseReleased", 20, 20, 0);
        try tab.expect("move 280,30; move -80,-80; up -80,-80", "says()");
        try mouse(tab, "mouseMoved", 25, 25, 0);
        try tab.expect("; page mousemove", "says()");
    }
}
