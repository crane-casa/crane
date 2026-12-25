//! A page has loaded when the images and the fonts that its styles use are there too (GitHub #1418). Chrome 160 and Firefox 162 ask for them
//! before the load event, and it waits (wpt-results/lanes/cmds1/evidence/styleres/). Crane asked in the page's first frame: a page that measured
//! its text as it loaded had the fallback font, and a client that went on at the load had no request for them.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

fn page(comptime path: []const u8, comptime body: []const u8) events.Page {
    return .{ path, "<!doctype html><title>" ++ path ++ "</title><script>loaded = 0; onload = () => loaded++</script>" ++ body, "" };
}

const pages = [_]events.Page{
    page("/background", "<style>div { background: url(/held) }</style><div>x</div>"),
    page("/before", "<style>div::before { content: url(/held) }</style><div>x</div>"),
    page("/font", "<style>@font-face { font-family: f; src: url(/held) } div { font-family: f }</style><div>x</div>"),
    page("/inline", "<div style='border-image: url(/held) 1'>x</div>"),
    page("/svg", "<svg><rect width=9 height=9 style='fill: url(/held#a)'></svg>"),
    page("/linked", "<link rel=stylesheet href=/sheet.css><div>x</div>"),
    page("/late", "<div>x</div><script>document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: '/sheet.css' }))</script>"),
    page("/frame", "<iframe srcdoc='<style>div { background: url(/held) }</style><div>x</div>'></iframe>"),
    // Nothing of these is used.
    page("/hidden", "<style>div { background: url(/held); display: none }</style><div>x</div>"),
    page("/unused", "<style>@font-face { font-family: f; src: url(/held) } p { font-family: f }</style><div>x</div>"),
    // Used after the page has loaded.
    page("/after", "<div id=d>x</div><script>addEventListener('load', () => { d.style.background = 'url(/held)' })</script>"),
    // The page has these bytes.
    page("/data", "<div style='background: url(data:image/gif;base64,R0lGODlhAQABAAAAACw=)'>x</div><script>document.addEventListener('DOMContentLoaded', () => setTimeout(() => { early = loaded }))</script>"),
    page("/missing", "<style>div { background: url(/nowhere) }</style><div>x</div>"),
    .{ "/held", "x", "Content-Type: image/png\r\n" },
    .{ "/sheet.css", "div { background: url(/held) }", "Content-Type: text/css\r\n" },
};

const Page = struct {
    fx: events.Fixture = .{},
    tab: Tab = undefined,

    fn start(self: *Page) !void {
        try self.fx.start(.{}, &pages);
        self.tab = .first(&self.fx);
        errdefer self.fx.stop();
        _ = try self.tab.ok("Page.enable", .{});
    }

    fn stop(self: *Page) void {
        self.fx.stop();
    }

    /// Navigate to `path`. Where the log was.
    fn go(self: *Page, path: []const u8) !usize {
        const from = self.fx.rec.log.items.len;
        _ = try self.tab.ok("Page.navigate", .{ .url = try self.tab.format("{s}{s}", .{ self.fx.origin, path }) });
        return from;
    }
};

test "a page's load waits for the images and the fonts that its styles use" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    for ([_][]const u8{ "/background", "/before", "/font", "/inline", "/svg", "/linked", "/late", "/frame" }) |path| {
        errdefer std.debug.print("at {s}\n", .{path});
        it.fx.site.hold("/held");
        const from = try it.go(path);
        try testing.expect(it.fx.site.awaitHeld());
        // It was asked for, and the page has not loaded yet.
        try it.tab.expect("interactive 0", "document.readyState + ' ' + loaded");
        try testing.expectEqual(null, it.fx.rec.eventIndex("Page.loadEventFired", it.tab.session, from, &.{}));
        it.fx.site.letGo();
        _ = try it.tab.hears("Page.loadEventFired", from, &.{});
        try it.tab.expect("complete 1", "document.readyState + ' ' + loaded");
    }
}

test "a page's load waits for no image or font that is not used, is not there, or is used later" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    it.fx.site.hold("/held");
    for ([_][]const u8{ "/hidden", "/unused", "/after", "/missing" }) |path| {
        errdefer std.debug.print("at {s}\n", .{path});
        _ = try it.tab.hears("Page.loadEventFired", try it.go(path), &.{});
        try it.tab.expect("complete 1", "document.readyState + ' ' + loaded");
    }
}

test "a page's load does not wait for an image that the page has in it" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    // In the task of the parser, as without it: before a timer that the end of the parser set.
    _ = try it.tab.hears("Page.loadEventFired", try it.go("/data"), &.{});
    try it.tab.expect("1", "new Promise(f => setTimeout(() => f(early), 0))");
}
