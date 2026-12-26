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

/// `text`, made a sheet of the document by script.
fn adopted(comptime text: []const u8) []const u8 {
    return "<script>{ const s = new CSSStyleSheet(); s.replaceSync(`" ++ text ++ "`); document.adoptedStyleSheets = [s] }</script><div>x</div>";
}

const uses = "<style>div { background-image: var(--bg) }</style>";

/// An image that a custom property names, or a function, wherever that is written (wpt-results/lanes/cmds1/evidence/styleres/customs.txt: Chrome 160 waits for each,
/// and Firefox 162 for each but those of @function, which it does not have).
const named = [_]events.Page{
    page("/sheet", "<style>:root { --bg: url(/held) } div { background: var(--bg) }</style><div>x</div>"),
    page("/fallback", "<style>div { background: var(--none, url(/held)) }</style><div>x</div>"),
    page("/attribute", uses ++ "<div style='--bg: url(/held)'>x</div>"),
    page("/set", uses ++ "<div id=d>x</div><script>d.style.setProperty('--bg', 'url(/held)')</script>"),
    page("/typed", uses ++ "<div id=d>x</div><script>d.attributeStyleMap.set('--bg', 'url(/held)')</script>"),
    page("/string", "<style>:root { --s: '/held' } div { background-image: image-set(var(--s) 1x) }</style><div>x</div>"),
    page("/adopted", adopted(":root { --bg: url(/held) } div { background: var(--bg) }")),
    page("/adopted-fallback", adopted("div { background: var(--none, url(/held)) }")),
    page("/inserted", "<style id=s></style><script>s.sheet.insertRule('div { background: var(--bg) }'); s.sheet.insertRule(':root { --bg: url(/held) }')</script><div>x</div>"),
    page("/rule", "<style id=s>div { background: var(--bg) }</style><script>s.sheet.cssRules[0].style.setProperty('--bg', 'url(/held)')</script><div>x</div>"),
    page("/registered", "<script>CSS.registerProperty({ name: '--bg', syntax: '<image>', inherits: false, initialValue: 'url(/held)' })</script>" ++ uses ++ "<div>x</div>"),
    page("/property", "<style>@property --bg { syntax: '<image>'; inherits: false; initial-value: url(/held) }</style>" ++ uses ++ "<div>x</div>"),
    page("/adopted-property", adopted("@property --bg { syntax: '<image>'; inherits: false; initial-value: url(/held) } div { background-image: var(--bg) }")),
    page("/function", "<style>@function --bg() { result: url(/held) } div { background-image: --bg() }</style><div>x</div>"),
    page("/adopted-function", adopted("@function --bg() { result: url(/held) } div { background-image: --bg() }")),
    page("/parameter", adopted("@function --bg(--x: url(/held)) { result: var(--x) } div { background-image: --bg() }")),
    page("/shadow", "<div id=h style='--bg: url(/held)'></div><script>h.attachShadow({ mode: 'open' }).innerHTML = '<style>p { background: var(--bg) }</style><p>x</p>'</script>"),
};

const pages = named ++ [_]events.Page{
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

/// The page at `path` asks for what its styles use, and has not loaded until that is there.
fn waitsAt(it: *Page, path: []const u8) !void {
    errdefer std.debug.print("at {s}\n", .{path});
    it.fx.site.hold("/held");
    const from = try it.go(path);
    try testing.expect(it.fx.site.awaitHeld());
    try it.tab.expect("interactive 0", "document.readyState + ' ' + loaded");
    try testing.expectEqual(null, it.fx.rec.eventIndex("Page.loadEventFired", it.tab.session, from, &.{}));
    it.fx.site.letGo();
    _ = try it.tab.hears("Page.loadEventFired", from, &.{});
    try it.tab.expect("complete 1", "document.readyState + ' ' + loaded");
}

test "a page's load waits for the images and the fonts that its styles use" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    for ([_][]const u8{ "/background", "/before", "/font", "/inline", "/svg", "/linked", "/late", "/frame" }) |path| try waitsAt(&it, path);
}

test "a page's load waits for an image that a custom property names, wherever that is written" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    for (named) |one| try waitsAt(&it, one[0]);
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
