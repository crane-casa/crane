//! A page whose rendering waits for a script or a style sheet, and that goes to another page meanwhile, is not shown without them: the navigation cancels what it loads, and that is no reason to draw it
//! (HTML 3.1.6 "render-blocked", 7.4.2.2 "navigate" step 24.3; GitHub #2336).
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// It is left at once, and tells the site what it has said after as many turns as twenty frames take. (A client's commands wait as long as a navigation does.)
fn waits(comptime what: []const u8, comptime next: []const u8) []const u8 {
    return "<!doctype html><title>waits</title>" ++
        \\<script>
        \\globalThis.said = []; addEventListener('pagereveal', () => said.push('revealed')); requestAnimationFrame(() => said.push('frame'));
        \\globalThis.shown = () => new Promise((done) => { const id = setInterval(() => { if (said.length === 2) { clearInterval(id); done(said.join()); } }, 17); });
    ++ "setTimeout(() => { location.href = '" ++ next ++ "'; let n = 0; const id = setInterval(() => { if (++n === 20) { clearInterval(id); fetch('/told-' + (said.join('-') || 'nothing')); } }, 17); }, 0);</script>" ++ what ++ "<body>text";
}

const late_script = "<script async blocking=render src=/late.js></script>";

const site_pages = [_]events.Page{
    .{ "/script", waits(late_script, "/next"), "" },
    .{ "/sheet", waits("<link rel=stylesheet href=/late.css>", "/next"), "" },
    .{ "/stays", waits(late_script, "/nothing"), "" },
    .{ "/late.js", "", "" },
    .{ "/late.css", "", "Content-Type: text/css\r\n" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/nothing", "", events.status_line ++ "204 No Content\r\n" },
};

/// `page`, which waits for `late` and goes to `next`, both of which are held: neither is there when it tells what it has said.
fn expectUnseen(fx: *events.Fixture, page: []const u8, late: []const u8, next: []const u8) !void {
    errdefer if (fx.site.takeAsked(testing.allocator)) |asked| {
        std.debug.print("{s} asked for\n{s}\n", .{ page, asked });
        testing.allocator.free(asked);
    } else |_| {};
    const tab: Tab = .first(fx);
    fx.site.hold(late);
    fx.site.holdToo(next);
    _ = try tab.ok("Page.navigate", .{ .url = try tab.format("{s}{s}", .{ fx.origin, page }) });
    try testing.expect(fx.site.awaitAsked(next));
    try testing.expect(fx.site.awaitAsked("/told-nothing"));
    fx.site.letGoOf(next);
}

test "a page that is left before its render-blocking script or style sheet came is not shown without it (GitHub #2336)" {
    for ([_][2][]const u8{ .{ "/script", "/late.js" }, .{ "/sheet", "/late.css" } }) |case| {
        var fx: events.Fixture = .{};
        try fx.start(.{}, &site_pages);
        defer fx.stop();
        defer fx.site.letGo();
        try expectUnseen(&fx, case[0], case[1], "/next");
    }
}

test "a page that is left for nothing is shown, whether what it waited for came or not (GitHub #2336)" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &site_pages);
    defer fx.stop();
    defer fx.site.letGo();
    try expectUnseen(&fx, "/stays", "/late.js", "/nothing");
    try testing.expectEqualStrings("revealed,frame", try Tab.first(&fx).says("shown()"));
}
