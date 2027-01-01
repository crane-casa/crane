//! A client acts for a person in a frame of another site, which takes no focus by itself: a click of Input.dispatchMouseEvent on a field there, and DOM.focus,
//! give it the focus, the keys go there, and its script leads them on to the next field (HTML 6.6.6, "allow focus steps").
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        "<!doctype html><title>page</title><style>body { margin: 0 } input { display: block; width: 200px; height: 30px; margin: 0; padding: 0; border: 0 } iframe { display: block; width: 300px; height: 100px; border: 0 }</style>" ++
            "<input id=own><iframe id=f></iframe><script>let heard = []; onmessage = (event) => heard.push(event.data);" ++
            "const ready = new Promise(done => f.onload = () => done('ready')); f.src = 'http://other.localhost:' + location.port + '/frame';" ++
            // What the frame says of itself, once it has done what was asked of it before.
            "const says = () => new Promise(done => { onmessage = (event) => done([document.activeElement.id, event.data].join()); f.contentWindow.postMessage('say', '*'); });</script>",
        "",
    },
    .{
        "/frame",
        "<!doctype html><style>body { margin: 0 } input { display: block; width: 200px; height: 30px; margin: 0; padding: 0; border: 0 }</style><input id=one><input id=two><script>" ++
            // As a sign-in form does: two letters, and the next field has the focus.
            "one.oninput = () => { if (one.value.length == 2) two.focus(); };" ++
            "onmessage = (event) => { if (event.data != 'say') eval(event.data); event.source.postMessage([document.hasFocus(), document.activeElement.id || '-', one.value, two.value].join(), '*'); };</script>",
        "",
    },
};

fn press(tab: Tab, x: u32, y: u32) !void {
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try tab.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = x, .y = y, .button = "left", .clickCount = 1 });
}

fn write(tab: Tab, letters: []const u8) !void {
    for (letters) |letter| {
        const text = [_]u8{letter};
        _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = "keyDown", .key = text[0..], .text = text[0..] });
        _ = try tab.ok("Input.dispatchKeyEvent", .{ .type = "keyUp", .key = text[0..] });
    }
}

test "a click of a client's and DOM.focus give a field in a frame of another site the focus and the keys" {
    for (events.forms) |own_processes| {
        errdefer std.debug.print("a process for each page: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        for ([_]enum { click, focus }{ .click, .focus }) |way| {
            errdefer std.debug.print("by {t}\n", .{way});
            try tab.go("/page");
            try tab.expect("ready", "ready");
            // By itself it gets nothing.
            try tab.run("own.focus()");
            try tab.run("f.contentWindow.postMessage('one.focus()', '*')");
            try tab.expect("own,false,-,,", "says()");
            switch (way) {
                .click => try press(tab, 20, 45),
                .focus => {
                    const at = try tab.ok("DOM.getNodeForLocation", .{ .x = 20, .y = 45 });
                    _ = try tab.ok("DOM.focus", .{ .backendNodeId = at.object.get("backendNodeId").?.integer });
                },
            }
            try tab.expect("f,true,one,,", "says()");
            try write(tab, "abc");
            try tab.expect("f,true,two,ab,c", "says()");
        }
    }
}
