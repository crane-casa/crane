//! What a client hears when a page, or a frame in it, calls window.stop() (GitHub #1444, #1446): of each frame that was loading that it has stopped,
//! and the load of a page that waited for nothing but frames. A client that goes to a page waits for one or the other. Chrome 160 says what is
//! expected of each case (wpt-results/lanes/cmds1/evidence/stop/stoptold.py).

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

fn page(comptime path: []const u8, comptime body: []const u8) events.Page {
    return .{ path, "<!doctype html><title>" ++ path ++ "</title>" ++ body, "" };
}

const pages = [_]events.Page{
    page("/image", "<img src=/held>"),
    page("/script", "<p>x<script src=/held></script>"),
    page("/frame", "<iframe src=/image></iframe>"),
    page("/both", "<img src=/held><iframe src=/image></iframe>"),
    page("/slow", "<iframe src=/held></iframe>"),
    .{ "/held", "x", "Content-Type: image/png\r\n" },
};

const page_alone = "frameStoppedLoading F1";
const frame_and_load = "frameStoppedLoading F2\nloadEventFired\nframeStoppedLoading F1";

test "a client hears that a page that calls stop() has stopped loading, and its load where it waited for its frames" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    try fx.enable();
    const tab: Tab = .first(&fx);
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "/image", "stop()", page_alone },
        .{ "/script", "stop()", page_alone },
        .{ "/frame", "stop()", frame_and_load },
        .{ "/frame", "frames[0].stop()", frame_and_load },
        .{ "/both", "stop()", "frameStoppedLoading F2\nframeStoppedLoading F1" },
        .{ "/slow", "stop()", frame_and_load },
    }) |case| {
        const path, const call, const chrome = case;
        errdefer std.debug.print("{s} {s}\n", .{ path, call });
        fx.names.clearRetainingCapacity();
        fx.site.hold("/held");
        _ = try tab.tell("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ fx.origin, path }) });
        try std.testing.expect(fx.site.awaitHeld());
        // The page has what it said of itself, and waits.
        const inner = if (std.mem.eql(u8, path, "/frame") or std.mem.eql(u8, path, "/both")) "frames[0].document.images.length === 1" else "true";
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on(path)) {
            if (std.mem.eql(u8, "true", tab.says(try tab.format("location.pathname === '{s}' && {s}", .{ path, inner })) catch "")) break;
        }
        try fx.skip();
        _ = try fx.evaluate(try tab.format("{s}, ''", .{call}));
        try fx.settle();
        try fx.expectHeard(chrome, .{ .methods = &.{ "frameStoppedLoading", "loadEventFired" } });
        fx.site.letGo();
    }
}
