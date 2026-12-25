//! A page whose frame starts a navigation that makes no document - a download, a 204 - while
//! the frame is still loading (GitHub #1244): the page loads, as in Chrome for Testing
//! 160.0.8195.19 (wpt-results/lanes/cmds1/evidence/downloads/objload-chrome160.txt and
//! duringload-chrome160.txt).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

/// A page that follows a link to `to` as it is parsed, and says whether it loads.
fn starts(comptime to: []const u8, comptime more: []const u8) []const u8 {
    return "<!doctype html><title>starts</title><script>top.said = 'the frame does not load'; addEventListener('load', () => top.said = 'the frame loads')</script>" ++ more ++
        "<a href=" ++ to ++ ">a</a><script>document.querySelector('a').click()</script>";
}

const pages = [_]events.Page{
    .{ "/other", "<!doctype html><title>other</title><p>a page of some length, which comes in two halves</p>", "" },
    .{ "/report", "report", "Content-Type: application/pdf\r\nContent-Disposition: attachment\r\n" },
    .{ "/starts", starts("/report", ""), "" },
    // The site has no content for it.
    .{ "/starts-nothing", starts("/favicon.ico", ""), "" },
    .{ "/starts-around", starts("/report", "<iframe src=/other></iframe>"), "" },
    .{ "/frame", "<!doctype html><title>page</title><iframe src=/starts></iframe>", "" },
    .{ "/nothing", "<!doctype html><title>page</title><iframe src=/starts-nothing></iframe>", "" },
    .{ "/object", "<!doctype html><title>page</title><object data=/starts type=text/html></object>", "" },
    .{ "/sandbox", "<!doctype html><title>page</title><iframe sandbox=\"allow-scripts allow-same-origin\" src=/starts></iframe>", "" },
    .{ "/around", "<!doctype html><title>page</title><iframe src=/starts-around></iframe>", "" },
    .{ "/late", "<!doctype html><title>late</title><script>location.href = '/report'</script>", "" },
};

test "a page loads whose frame starts a download, or gets nothing, as it loads itself" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    _ = try page.ok("Page.enable", .{});
    for ([_][]const u8{ "/frame", "/nothing", "/object", "/sandbox", "/around" }) |path| {
        errdefer std.debug.print("the page of {s}\n", .{path});
        const from = fx.rec.log.items.len;
        _ = try page.ok("Page.navigate", .{ .url = try page.format("{s}{s}", .{ fx.origin, path }) });
        _ = try page.hears("Page.loadEventFired", from, &.{});
        // The frame's own page does not, whose load the navigation has ended.
        try page.expect("page: the frame does not load, complete", "`${document.title}: ${said}, ${document.readyState}`");
    }
}

test "a page that starts a download as it loads is as it was, and so is a frame that it makes meanwhile" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const client: Tab = .browser(&fx);
    _ = try client.ok("Browser.setDownloadBehavior", .{ .behavior = "deny", .eventsEnabled = true });
    _ = try page.ok("Page.enable", .{});
    fx.site.hold("/report");
    fx.site.holdHalf("/other", false);
    const from = fx.rec.log.items.len;
    _ = try page.ok("Page.navigate", .{ .url = try page.format("{s}/late", .{fx.origin}) });
    try testing.expect(fx.site.awaitHeld());
    try page.run("framed = new Promise(done => { const f = document.createElement('iframe'); f.onload = () => done(f.contentDocument.title); f.src = '/other'; document.head.append(f) })");
    try testing.expect(fx.site.awaitAsked("/other"));
    // The download's answer, and then the rest of the frame's.
    fx.site.hold("/late");
    _ = try client.hears("Browser.downloadWillBegin", from, &.{});
    fx.site.letGo();
    try page.expect("other", "framed");
    try page.expect("late, complete", "`${document.title}, ${document.readyState}`");
    try testing.expectEqual(null, fx.rec.eventIndex("Page.loadEventFired", page.session, from, &.{}));
}
