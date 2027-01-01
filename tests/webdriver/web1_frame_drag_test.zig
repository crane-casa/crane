//! A drag of a driver's, by Perform Actions, goes as one of a hand (html/web1_frame_drag_test.zig): the frame that the button went down in has the mouse
//! until the release, wherever that is (GitHub #2591).
const std = @import("std");
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/page", "<!doctype html><title>page</title><style>body { margin: 0 } iframe { position: absolute; left: 100px; top: 100px; width: 200px; height: 200px; border: 0 }</style><iframe id=f src=/frame></iframe><script>window.heard = []; for (const type of ['mousemove', 'mouseup']) addEventListener(type, event => heard.push('page ' + type));</script>", "" },
    .{ "/frame", "<!doctype html><style>body { margin: 0 }</style><script>for (const type of ['mousedown', 'mousemove', 'mouseup']) addEventListener(type, event => parent.heard.push(type + ' ' + event.clientX + ',' + event.clientY));</script>", "" },
};

test "a driver's drag out of a frame is the frame's until the release" {
    for (Client.forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var client: Client = undefined;
        try client.start(form, &pages);
        defer client.stop();
        try client.go("/page");
        try client.expect("null", .POST, "/actions",
            \\{"actions":[{"type":"pointer","id":"mouse","parameters":{"pointerType":"mouse"},"actions":[
            \\{"type":"pointerMove","x":110,"y":110},{"type":"pointerDown","button":0},{"type":"pointerMove","x":380,"y":130},{"type":"pointerUp","button":0},{"type":"pointerMove","x":20,"y":20}]}]}
        );
        try client.expectRun("[\"mousemove 10,10\",\"mousedown 10,10\",\"mousemove 280,30\",\"mouseup 280,30\",\"page mousemove\"]", "return heard");
    }
}
