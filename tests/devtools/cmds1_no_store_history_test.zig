//! A page that said `Cache-Control: no-store` is asked for again when the user goes back to it (GitHub #1550): kept, it showed what a user
//! who had signed out in between must not see, as the server had said.
//!
//! Chrome 160 keeps such a page, and lets go of it once a cookie that it can see changes. Firefox keeps none, Safari none that came over
//! HTTPS (both from their sources). In all three the page's own answer decides, not a frame's nor what the page's script fetched.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/away", "<!doctype html><title>away</title>", "" },
    .{ "/private", "<!doctype html><title>private</title>", "Cache-Control: no-store\r\n" },
    .{ "/listed", "<!doctype html><title>listed</title>", "Cache-Control: private, max-age=0,No-Store\r\n" },
    .{ "/lines", "<!doctype html><title>lines</title>", "Cache-Control: private\r\ncache-control: no-store\r\n" },
    .{ "/plain", "<!doctype html><title>plain</title>", "" },
    .{ "/revalidated", "<!doctype html><title>revalidated</title>", "Cache-Control: no-cache, x-no-store, private=\"no-store\"\r\n" },
    .{ "/framing", "<!doctype html><title>framing</title><iframe src=/private></iframe>", "" },
    .{ "/fetching", "<!doctype html><title>fetching</title><script>onload = () => fetch('/private').then(r => r.text()).then(() => document.title = 'fetched')</script>", "" },
};

/// `page` from /away to `path` and to /away again, and one step back: what it says there.
fn back(page: Tab, path: []const u8) ![]const u8 {
    try page.go("/away");
    try page.go(path);
    // Its script is done: a request on its way is another reason to keep no page.
    if (std.mem.eql(u8, path, "/fetching")) try page.expect("fetched", "new Promise(done => { const look = () => document.title == 'fetched' ? done(document.title) : setTimeout(look); look() })");
    try page.run("var here = 1");
    try page.go("/away");
    const history = try page.ok("Page.getNavigationHistory", .{});
    const entries = cdp.at(history, "entries").?.array.items;
    _ = try page.ok("Page.navigateToHistoryEntry", .{ .entryId = cdp.at(entries[entries.len - 2], "id").?.integer });
    try page.fx.settle();
    return page.says("location.pathname + (window.here ? ', the page of before' : ', a page of its own: ' + JSON.stringify(performance.getEntriesByType('navigation')[0].notRestoredReasons?.reasons.map(r => r.reason)))");
}

test "a page that said no-store is asked for again on the way back" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    for ([_][]const u8{ "/private", "/listed", "/lines" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        const from = fx.rec.log.items.len;
        const expected = try page.format("{s}, a page of its own: [\"response-cache-control-no-store\"]", .{path});
        try testing.expectEqualStrings(expected, try back(page, path));
        const told = fx.rec.at(try page.hears("Page.backForwardCacheNotUsed", from, &.{}));
        const why = cdp.at(told, "params.notRestoredExplanations").?.array.items;
        try testing.expectEqual(1, why.len);
        try testing.expectEqualStrings("MainResourceHasCacheControlNoStore", cdp.stringAt(why[0], "reason").?);
        try testing.expectEqualStrings("Circumstantial", cdp.stringAt(why[0], "type").?);
    }
}

test "a page that did not say no-store itself is there as it was" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    for ([_][]const u8{ "/plain", "/revalidated", "/framing", "/fetching" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        try testing.expectEqualStrings(try page.format("{s}, the page of before", .{path}), try back(page, path));
    }
}
