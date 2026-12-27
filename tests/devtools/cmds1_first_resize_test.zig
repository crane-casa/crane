//! The first change of a page's size, as a client makes it (GitHub #1689): Playwright's setViewportSize(), Puppeteer's setViewport() and
//! resize(), which send Emulation.setDeviceMetricsOverride and Browser.setContentsSize.
//!
//!     const heard = page.evaluate(() => new Promise(r => addEventListener('resize', r)));
//!     await page.setViewport({ width: 700, height: 500 });
//!     await heard;
//!
//! waited for ever in a page that had drawn no frame since: what its size was compared with was noted with the first frame, and that came
//! after the change. Chrome 160, Firefox 162 and WebKit 27.2 say it to the window and then to its visualViewport, each time
//! (wpt-results/lanes/cmds1/evidence/names/vv-all.txt and resize-all.txt).

const std = @import("std");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const listen = "said = []; addEventListener('resize', () => said.push('window ' + innerWidth)); visualViewport.addEventListener('resize', () => said.push('visualViewport ' + visualViewport.width)); matchMedia('(max-width: 650px)').onchange = e => said.push('media ' + e.matches);";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><p>text</p>", "" },
    .{ "/listens", "<!doctype html><title>listens</title><script>" ++ listen ++ "</script><p>text</p>", "" },
};

/// What the page has heard since it was asked before, once two updates of its rendering have gone by.
const heard = "new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(said.splice(0).join(', ')))))";

const Size = struct { width: u32, height: u32 };

fn resize(tab: Tab, size: Size) !void {
    _ = try tab.ok("Emulation.setDeviceMetricsOverride", .{ .width = size.width, .height = size.height, .deviceScaleFactor = 1, .mobile = false });
}

/// A tab at its first page, which nothing has navigated.
fn blank(fx: *events.Fixture) !Tab {
    const made = try Tab.browser(fx).ok("Target.createTarget", .{ .url = "about:blank" });
    return (Tab{ .fx = fx, .target = cdp.stringAt(made, "targetId").? }).another();
}

test "a page hears of the first change of its size, whenever it has begun to listen" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const first = try blank(&fx);
    const gone_to = try blank(&fx);
    try gone_to.go("/page");
    const data = try blank(&fx);
    try data.go("data:text/html,<p>x</p>");
    for ([_]Tab{ first, gone_to, data }, 0..) |tab, i| {
        errdefer std.debug.print("page {d}\n", .{i});
        try tab.run(listen);
        try resize(tab, .{ .width = 700, .height = 500 });
        try tab.expect("window 700, visualViewport 700", heard);
        try resize(tab, .{ .width = 600, .height = 500 });
        try tab.expect("window 600, visualViewport 600, media true", heard);
        // The same again is no change, and the height alone is one.
        try resize(tab, .{ .width = 600, .height = 500 });
        try tab.expect("", heard);
        try resize(tab, .{ .width = 600, .height = 400 });
        try tab.expect("window 600, visualViewport 600", heard);
    }
}

test "a page that begins with a client's size hears of none before it is changed" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = try blank(&fx);
    try resize(tab, .{ .width = 700, .height = 500 });
    try tab.go("/listens");
    try tab.expect("", heard);
    try tab.go("/listens");
    try tab.expect("", heard);
    try resize(tab, .{ .width = 640, .height = 500 });
    try tab.expect("window 640, visualViewport 640, media true", heard);
}

test "the first change of a page's window is heard too" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab = try blank(&fx);
    try tab.go("/page");
    try tab.run(listen);
    const window = try Tab.browser(&fx).ok("Browser.getWindowForTarget", .{ .targetId = tab.target });
    _ = try Tab.browser(&fx).ok("Browser.setContentsSize", .{ .windowId = cdp.at(window, "windowId").?.integer, .width = 700, .height = 500 });
    try tab.expect("window 700, visualViewport 700", heard);
}
