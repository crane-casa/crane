//! history.replaceState() and pushState() in a page that snaps lay nothing out (GitHub #2260).
//!
//! The entry that is left keeps where the page was scrolled to (HTML 7.4.6.5, "save persisted state"). A script that asks where a page that snaps is scrolled
//! to has it laid out and snapped first (CSS Scroll Snap 1, 4.1.3), and the entry asked in the same way: a page that says its address again while it starts, as
//! many frameworks do, was laid out whole for it, and once more for what it changed next. That was 326 of 1,763 million cycles until a recorded page of a
//! note-taking service has loaded.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectSaid(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn keepsItsPlace() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>body { margin: 0 } html { scroll-snap-type: y proximity } p { height: 400px; margin: 0; scroll-snap-align: start } .wide p { height: 401px }</style>'; " ++
        "document.body.innerHTML = '<p>x</p>'.repeat(20); scrollTo(0, 800);");
    try page.settle();
    try expectSaid(page, "scrollY", "800");
    const bp = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
    const before = platform.adapter.layoutPasses(bp);
    try page.run("document.body.className = 'wide'; history.replaceState(1, ''); history.pushState(2, '', '#two');");
    try testing.expectEqual(before, platform.adapter.layoutPasses(bp));
    // The entry has where the page was, and a script that asks still has the page laid out as it is now.
    try expectSaid(page, "document.querySelectorAll('p')[2].offsetTop + ' ' + scrollY", "802 802");
    try page.run("scrollTo(0, 0); history.back();");
    try page.settle();
    try expectSaid(page, "history.state + ' ' + (scrollY >= 800)", "1 true");
}

test "replaceState() and pushState() in a page that snaps lay nothing out" {
    try helpers.onFreshThread(keepsItsPlace);
}
