//! What a page changes as it loads has its transition (GitHub #1378). A page that fades in, or takes its loading screen away, puts a class on
//! in its `load` listener and waits for the `transitionend`: the change starts from the styles that the page has before it hears of its load,
//! as in Chrome 160 and Firefox 162 (wpt-results/lanes/cmds1/evidence/loadstyle/), and not first from those of its first frame.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const styles = "<style>div { transition: opacity 0.05s } .dim { opacity: 0.5 }</style>";
const shown = "<div id=box>shown</div>";
/// `go` makes the change; `running` is how many transitions it started, and `ended` what the first one was of.
const change =
    \\<script>
    \\const ended = new Promise(f => box.ontransitionend = e => f(e.propertyName));
    \\var changed; const running = new Promise(f => changed = f);
    \\const go = () => { box.className = 'dim'; changed(document.getAnimations().length) };
    \\
;

fn page(comptime path: []const u8, comptime when: []const u8) events.Page {
    return .{ path, "<!doctype html><title>t</title>" ++ styles ++ shown ++ change ++ when ++ "</script>", "" };
}

const pages = [_]events.Page{
    page("/load", "onload = go"),
    page("/microtask", "onload = () => Promise.resolve().then(go)"),
    page("/pageshow", "onpageshow = go"),
    page("/timer", "onload = () => setTimeout(go)"),
    page("/parsed", "document.addEventListener('DOMContentLoaded', go)"),
    page("/frame", "</script><iframe srcdoc=\"" ++ styles ++ shown ++ "<script>onload = () => { box.className = 'dim'; parent.changed(document.getAnimations().length) }</script>\"></iframe><script>"),
    // A sheet that a script made, and no element owns.
    page("/adopted", "const sheet = new CSSStyleSheet; sheet.replaceSync(document.querySelector('style').textContent); document.querySelector('style').remove(); document.adoptedStyleSheets = [sheet]; onload = go"),
    // Its load waits for the picture.
    page("/picture", "document.addEventListener('DOMContentLoaded', () => setTimeout(go))</script><img src=/held><script>"),
    // The sheet of its head holds the page's first picture back, and comes once the parser is done.
    .{ "/sheet", "<!doctype html><title>t</title><style>div { transition: opacity 0.05s }</style><script>let runs = 0; document.ontransitionrun = () => runs++</script><link rel=stylesheet href=/sheet.css>" ++ shown, "" },
    .{ "/sheets", "<!doctype html><title>t</title><link rel=stylesheet href=/sheet.css><link rel=stylesheet href=/other.css>" ++ shown, "" },
    .{ "/held", "", "Content-Type: image/png\r\n" },
    .{ "/other.css", "p { color: green }", "Content-Type: text/css\r\n" },
    .{ "/sheet.css", "div { opacity: 0.9 } .dim { opacity: 0.5 }", "Content-Type: text/css\r\n" },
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

    /// Navigate to `path`, whose load waits for what the site holds, until its parser is done. Where the log was.
    fn parsed(self: *Page, path: []const u8, held: []const u8) !usize {
        self.fx.site.hold(held);
        const from = self.fx.rec.log.items.len;
        _ = try self.tab.ok("Page.navigate", .{ .url = try self.tab.format("{s}{s}", .{ self.fx.origin, path }) });
        _ = try self.tab.hears("Page.domContentEventFired", from, &.{});
        return from;
    }
};

test "a change that a page makes when it hears of its load has a transition, and the page hears that it ends" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    for ([_][]const u8{ "/load", "/microtask", "/pageshow", "/timer" }) |path| {
        errdefer std.debug.print("at {s}\n", .{path});
        try it.tab.go(path);
        try it.tab.expect("1", "running");
        try it.tab.expect("opacity", "ended");
    }
    // A frame's page, by its own load.
    try it.tab.go("/frame");
    try it.tab.expect("1", "running");
    // The end of the parser is no style change event: a listener of it changes styles that the page never had, as in both browsers.
    try it.tab.go("/parsed");
    try it.tab.expect("0", "running");
}

test "a transition that a sheet declares which a script made starts too" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    try it.tab.go("/adopted");
    try it.tab.expect("1", "running");
    try it.tab.expect("opacity", "ended");
}

test "a page has its styles from the end of its parser, and does not wait for its pictures to have them" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    const from = try it.parsed("/picture", "/held");
    try it.tab.expect("1", "running");
    try it.tab.expect("opacity", "ended");
    it.fx.site.letGo();
    _ = try it.tab.hears("Page.loadEventFired", from, &.{});
}

test "a page has no styles while a sheet of its head is out, and the sheet starts no transition" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    const from = try it.parsed("/sheet", "/sheet.css");
    it.fx.site.letGo();
    _ = try it.tab.hears("Page.loadEventFired", from, &.{});
    try it.tab.expect("0 0.9", "new Promise(f => requestAnimationFrame(() => requestAnimationFrame(() => f(runs + ' ' + getComputedStyle(box).opacity))))");
    try it.tab.expect("1", "(box.className = 'dim', document.getAnimations().length)");
}

test "a client that writes a page and hears of its load changes it with a transition" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    try it.tab.go("/load");
    for (0..4) |_| {
        const from = it.fx.rec.log.items.len;
        // Playwright's page.setContent(), and its page.evaluate().
        try it.tab.run("document.open(); document.write(`<!doctype html>" ++ styles ++ shown ++ "`); document.close()");
        _ = try it.tab.hears("Page.loadEventFired", from, &.{});
        try it.tab.expect("opacity", "new Promise(f => { box.ontransitionend = e => f(e.propertyName); box.classList.add('dim'); if (!document.getAnimations().length) f('no transition') })");
    }
}

test "a client that goes on as a page has loaded has heard of the page's style sheets" {
    var it: Page = .{};
    try it.start();
    defer it.stop();
    // Playwright's CSS coverage over several pages: page.goto() after page.goto(). None of the sheets has a transition.
    for ([_][]const u8{ "DOM.enable", "CSS.enable" }) |method| _ = try it.tab.ok(method, .{});
    for (0..3) |_| {
        const from = it.fx.rec.log.items.len;
        try it.tab.go("/sheets");
        const loaded = it.fx.rec.eventIndex("Page.loadEventFired", it.tab.session, from, &.{}).?;
        var sheets: usize = 0;
        for (from..loaded) |i| {
            if (std.mem.eql(u8, cdp.stringAt(it.fx.rec.at(i), "method") orelse continue, "CSS.styleSheetAdded")) sheets += 1;
        }
        try testing.expectEqual(2, sheets);
    }
}
