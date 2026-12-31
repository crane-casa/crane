//! A frame without a name is told with its element's id (Page.Frame.name; GitHub #1317): Playwright finds it by `page.frame('id')` and `frame.name()`. Chrome 160.0.8195.19, asked with each change here (evidence:
//! stamp.mjs), says so too, and "" for one with neither; Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=/frame id=first></iframe><iframe src=/frame id=second name=named></iframe><iframe src=/frame></iframe>", "" },
    .{ "/frame", "<!doctype html><title>frame</title>", "" },
};

fn expectNames(page: Tab, want: []const u8) !void {
    const tree = try page.ok("Page.getFrameTree", .{});
    try testing.expectEqual(null, cdp.at(tree, "frameTree.frame.name"));
    var said: std.ArrayList(u8) = .empty;
    for (cdp.at(tree, "frameTree.childFrames").?.array.items) |child| try said.print(page.fx.arena_state.allocator(), "'{s}' ", .{cdp.stringAt(child, "frame.name").?});
    try testing.expectEqualStrings(want, said.items);
}

test "a frame's name is its own, else its element's id, else none" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        try expectNames(page, "'first' 'named' '' ");
        try page.run("document.querySelectorAll('iframe')[2].id = 'late'; first.id = 'changed'");
        try expectNames(page, "'changed' 'named' 'late' ");
        try page.run("frames[0].name = 'own'");
        try expectNames(page, "'own' 'named' 'late' ");
        const from = fx.rec.log.items.len;
        try page.run("frames[2].location = '/frame?again'");
        const navigated = fx.rec.at(try page.hears("Page.frameNavigated", from, &.{}));
        try testing.expectEqualStrings("late", cdp.stringAt(navigated, "params.frame.name").?);
    }
}
