//! A page that is reloaded goes, and the back/forward cache keeps none of it: no entry of the history leads back to it (GitHub #2004).
//! Each reload left the page before it there, so that ten reloads held nine pages for ten minutes.
//!
//! None of the browsers keeps it, read in their sources: Chrome (content/browser/renderer_host/render_frame_host_manager.cc,
//! ShouldSwapBrowsingInstance::kNo_Reload), Firefox (docshell/base/CanonicalBrowsingContext.cpp, AllowedInBFCache) and WebKit
//! (Source/WebCore/history/BackForwardCache.cpp, FrameLoadType::Reload).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const cdp = @import("cdp_client.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const heard = "<script>addEventListener('pagehide', e => { (sessionStorage.hidden ??= ''); sessionStorage.hidden += e.persisted ? 'kept ' : 'gone ' })</script>";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>" ++ heard ++ "<a id=same href=/page>this page</a> <a id=next href=/next>the next</a>", "" },
    .{ "/next", "<!doctype html><title>next</title>", "" },
    .{ "/framing", "<!doctype html><title>framing</title><iframe id=f src=/page></iframe>", "" },
};

/// The documents that are there once what nobody holds has gone.
fn documents(tab: Tab) !i64 {
    // (What a page's end leaves goes in tasks behind it.)
    for (0..3) |_| {
        _ = try tab.ok("HeapProfiler.collectGarbage", .{});
        try tab.run("0");
    }
    const metrics = cdp.at(try tab.ok("Performance.getMetrics", .{}), "metrics").?.array.items;
    for (metrics) |metric| if (std.mem.eql(u8, metric.object.get("name").?.string, "Documents")) return switch (metric.object.get("value").?) {
        .integer => |number| number,
        .float => |number| @intFromFloat(number),
        else => error.NoNumber,
    };
    return error.NoMetric;
}

/// `script` takes the page to itself again, and it has loaded.
fn again(fx: *events.Fixture, tab: Tab, script: ?[]const u8) !void {
    const from = fx.rec.log.items.len;
    if (script) |source| try tab.run(source) else _ = try tab.ok("Page.reload", .{});
    _ = try fx.rec.awaitEvent("Page.loadEventFired", tab.session, from, &.{});
}

test "a page that is reloaded ten times is there once, and one that a link has left comes back from the cache" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Performance.enable", .{});
    try tab.go("/page");
    // The page that the tab had before is another's.
    try again(&fx, tab, "location.replace('/page')");
    const one = try documents(tab);
    for ([_]?[]const u8{ null, "location.reload()", "location.replace(location.href)", "same.click()", "location.href = location.href" }) |script| {
        errdefer std.debug.print("{s}\n", .{script orelse "Page.reload"});
        try tab.run("sessionStorage.hidden = ''");
        for (0..10) |_| try again(&fx, tab, script);
        try testing.expectEqual(one, try documents(tab));
        // And it is told so.
        try tab.expect("gone gone gone gone gone gone gone gone gone gone ", "sessionStorage.hidden");
    }
    // Left by a link it is there beside the next, and shown again as it was, reloaded or not.
    try tab.run("window.mine = 'as it was'; sessionStorage.hidden = ''; next.click()");
    try tab.expect("/next kept ", "new Promise(there => { const look = () => location.pathname == '/next' && document.readyState == 'complete' ? there(location.pathname + ' ' + sessionStorage.hidden) : setTimeout(look, 1); look() })");
    try testing.expectEqual(one + 1, try documents(tab));
    for (0..3) |_| try again(&fx, tab, "location.reload()");
    try testing.expectEqual(one + 1, try documents(tab));
    const from = fx.rec.log.items.len;
    try tab.run("history.back()");
    _ = try fx.rec.awaitEvent("Page.frameNavigated", tab.session, from, &.{});
    try tab.expect("/page as it was", "location.pathname + ' ' + window.mine");
}

test "a frame that is reloaded ten times is there once" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Performance.enable", .{});
    try tab.go("/framing");
    const framing = try documents(tab);
    try tab.expect("done", "(async () => { for (let i = 0; i < 10; i++) { const loaded = new Promise(there => f.onload = there); f.contentWindow.location.reload(); await loaded } return 'done' })()");
    try testing.expectEqual(framing, try documents(tab));
}
