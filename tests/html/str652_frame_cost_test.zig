//! How many entries of the session history a page's frame has the engine go
//! over, from the frame's insertion to its load event, by how many the tab has
//! (GitHub #943). The history's own part, and what pages left behind add, are in
//! tests/html/navigation/str652_history_cost_test.zig; this is every ask of the
//! whole way: the navigable's creation, the navigation's commit, the push/replace
//! step for every navigable of the tab, the frame's own History and navigation
//! API.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const tabs = @import("inst2_tabs_fixture.zig");

const routes = [_]http.Route{
    .{ .path = "/page.html", .content_type = "text/html", .body = "<!doctype html><title>page</title><body>" },
};

/// A frame of the page comes, its document reads its history, and it has
/// loaded.
fn frameComes(place: places.Place) !void {
    try place.run("(w.loaded = 0, w.frame = document.createElement('iframe'), w.frame.onload = () => { w.loaded = w.frame.contentWindow.history.length + w.frame.contentWindow.navigation.entries().length }, w.frame.srcdoc = 'frame', document.body.append(w.frame), '')");
    try place.until("String(w.loaded > 0)");
    // The history's own queue is at its end.
    try place.turns(3);
}

fn visitsOf(count: usize) !u64 {
    const place = try places.Place.start(&routes, false);
    defer place.stop();
    try place.browser.navigate(places.origin ++ "/page.html", .window);
    try place.until("String(document.readyState === 'complete')");
    const window = tabs.hostWindow(place.browser) orelse return error.NoPage;
    const bc = dom.browser_state.browsingContextOf(window) orelse return error.NoPage;
    const history = try bc.jointHistory();
    // As that many pushState()s would have left it, had a tab no limit of its own (`max_steps`): a page's are limited too.
    history.most_steps = std.math.maxInt(u32);
    for (0..count) |_| try history.commitSameDocument(bc.id, places.origin ++ "/page.html#state", .null, .push, null);
    // What is made for the first frame alone is not counted.
    try frameComes(place);
    const before = history.entries.visits;
    try frameComes(place);
    return history.entries.visits - before;
}

test "a frame that comes to a page has the engine go over as many entries of the history with 1,000 behind the page as with 10" {
    const few = try visitsOf(10);
    const many = try visitsOf(1000);
    errdefer std.debug.print("{d} entries with 10 behind the page, {d} with 1,000\n", .{ few, many });
    try testing.expect(few > 0);
    // Its tasks can come in another order; one look at each entry would be
    // a thousand.
    try testing.expect(many < few + 100);
}
