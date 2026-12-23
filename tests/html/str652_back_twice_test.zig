//! The user goes back or forward while a Back is on its way (GitHub #984): each
//! press counts on from the one before it, and only the page that the last one
//! asked for is loaded. Chrome 160 counts from the entry that is pending
//! (NavigationControllerImpl::GetIndexForOffset) and Firefox 162 asks for the last
//! page alone (wpt-results/lanes/str652/click-evidence/probe4-5.txt).
//!
//! And a tab whose frame goes back does not wait for that frame's page to show its
//! own next one (GitHub #983): HTML finalizes a navigation behind the traversal
//! that runs, which waits for each of its pages. In Chrome 160 and Firefox 162 the
//! frame's Back goes with the page that the frame is in (click-evidence/
//! probe3.txt; docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

fn page(comptime path: []const u8, comptime title: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = path, .content_type = "text/html", .body = "<!doctype html><title>" ++ title ++ "</title>" ++ body };
}

fn held(comptime path: []const u8, comptime title: []const u8) http.Route {
    var route = page(path, title, "");
    route.held = true;
    route.held_after = 1;
    return route;
}

const routes = [_]http.Route{
    page("/framed.html", "framed", "<iframe></iframe><a href=/next.html>x</a><form action=/next.html method=post></form>"),
    held("/one.html", "one"),
    held("/two.html", "two"),
    page("/here.html", "here", ""),
    page("/next.html", "next", ""),
    .{ .path = "/nothing.html", .status = 204 },
};

/// The case's window at /here.html, with /one.html and /two.html behind it.
fn open(frame: bool) !Place {
    const place = try Place.startWith(&routes, frame, .{ .back_forward_cache_size = 0 });
    errdefer place.stop();
    try place.show("/one.html");
    for ([_][]const u8{ "two", "here" }) |name| {
        const goes = try std.fmt.allocPrint(testing.allocator, "(w.location.href = '/{s}.html')", .{name});
        defer testing.allocator.free(goes);
        try place.run(goes);
        try untilShown(place, name);
        try place.turns(1);
    }
    return place;
}

fn untilShown(place: Place, title: []const u8) !void {
    const condition = try std.fmt.allocPrint(testing.allocator, "w.document.title === '{s}' && w.document.readyState === 'complete'", .{title});
    defer testing.allocator.free(condition);
    try place.until(condition);
}

/// Until `path` was asked for the `n`th time.
fn untilAsked(place: Place, path: []const u8, n: u32) !void {
    for (0..500) |_| {
        if (place.server.count(path) >= n) return;
        try place.turns(1);
    }
    std.debug.print("{s} is asked for {d} times, not {d}\n", .{ path, place.server.count(path), n });
    return error.NeverAsked;
}

fn press(place: Place, delta: i32) !void {
    const tab = place.browser.current_context.?.browsing_context.?.id;
    try testing.expect(try place.browser.traverseHistoryByDelta(tab, delta));
}

test "Back, and Back again while the first one's page is waited for: the page that is two back comes, and does not wait for the other" {
    for ([_]bool{ false, true }) |frame| {
        const place = try open(frame);
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{place.window});
        try press(place, -1);
        try untilAsked(place, "/two.html", 2);
        try press(place, -1);
        try untilAsked(place, "/one.html", 2);
        place.server.release("/one.html");
        try untilShown(place, "one");
        place.server.release("/two.html");
        try place.turns(8);
        try place.expect("w.document.title", "one");
        try testing.expectEqual(@as(u32, 2), place.server.count("/one.html"));
        try testing.expectEqual(@as(u32, 2), place.server.count("/two.html"));
        try place.expect("history.length", "3");
        // The page that was left out is one forward.
        try press(place, 1);
        try untilShown(place, "two");
    }
}

test "Back twice at once asks for the page that is two back alone" {
    for ([_]bool{ false, true }) |frame| {
        const place = try open(frame);
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{place.window});
        try press(place, -1);
        try press(place, -1);
        place.server.release("/one.html");
        place.server.release("/two.html");
        try untilShown(place, "one");
        try place.turns(8);
        try place.expect("w.document.title", "one");
        try testing.expectEqual(@as(u32, 2), place.server.count("/one.html"));
        try testing.expectEqual(@as(u32, 1), place.server.count("/two.html"));
    }
}

test "Forward while Back waits for its page stays at the page that is shown, and loads nothing" {
    for ([_]bool{ false, true }) |by_page| for ([_]bool{ false, true }) |frame| {
        const place = try open(frame);
        defer place.stop();
        errdefer std.debug.print("{s}, Back by the {s}\n", .{ place.window, if (by_page) "page" else "user" });
        try place.run("(w.shown = 'the same document')");
        if (by_page) try place.run("(w.eval('history.back()'), '')") else try press(place, -1);
        try untilAsked(place, "/two.html", 2);
        try press(place, 1);
        try place.turns(8);
        place.server.release("/two.html");
        try place.turns(8);
        try place.expect("w.document.title + ', ' + w.shown", "here, the same document");
        try testing.expectEqual(@as(u32, 1), place.server.count("/here.html"));
        // Back is as it was.
        try press(place, -1);
        try untilShown(place, "two");
    };
}

test "there is no page before the first one, however far a Back is on its way" {
    const place = try open(false);
    defer place.stop();
    const tab = place.browser.current_context.?.browsing_context.?.id;
    try press(place, -2);
    try testing.expect(!try place.browser.traverseHistoryByDelta(tab, -1));
    place.server.release("/one.html");
    try untilShown(place, "one");
}

test "Back while the user's own reload waits for its page goes back at once" {
    const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = 0 });
    defer place.stop();
    try place.show("/here.html");
    try place.run("(w.location.href = '/two.html')");
    try untilShown(place, "two");
    try place.turns(1);
    try place.browser.reloadTraversable(place.browser.current_context.?.browsing_context.?.id);
    try untilAsked(place, "/two.html", 2);
    try press(place, -1);
    try untilShown(place, "here");
    place.server.release("/two.html");
    try place.turns(8);
    try place.expect("w.document.title + ' ' + history.length", "here 2");
}

// ============================================================================
// A frame's Back, and the tab
// ============================================================================

/// The tab is at /framed.html, and its frame goes back to /two.html, whose answer
/// waits: the frame shows /here.html still.
fn frameGoesBack() !Place {
    const place = try open(true);
    errdefer place.stop();
    try place.run("(w.eval('history.back()'), '')");
    try untilAsked(place, "/two.html", 2);
    return place;
}

const tab_shows_next = "location.pathname === '/next.html' && document.readyState === 'complete'";

test "the tab's next page is shown when it has come, though a frame's Back waits for its page still" {
    for ([_][]const u8{
        "(location.href = '/next.html')",
        "(location.replace('/next.html'), '')",
        "(document.querySelector('a').click(), '')",
        "(document.forms[0].submit(), '')",
        "address",
    }) |asks| {
        const place = try frameGoesBack();
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{asks});
        if (std.mem.eql(u8, asks, "address")) {
            const tab = place.browser.current_context.?.browsing_context.?.id;
            _ = try place.browser.navigateNavigable(tab, places.origin ++ "/next.html", .{});
        } else try place.run(asks);
        try place.until(tab_shows_next);
        const replaces = std.mem.indexOf(u8, asks, "replace") != null;
        try place.expect("history.length", if (replaces) "3" else "4");
        place.server.release("/two.html");
        try place.turns(8);
        try place.expect("location.pathname", "/next.html");
        if (replaces) continue;
        // The step before it is the one that was shown before the frame's Back.
        try press(place, -1);
        try place.until("location.pathname === '/framed.html' && w && w.document.title === 'here' && w.document.readyState === 'complete'");
    }
}

test "the tab's own reload does not wait for a frame's Back" {
    for ([_]bool{ false, true }) |user| {
        const place = try frameGoesBack();
        defer place.stop();
        errdefer std.debug.print("{s}\n", .{if (user) "the user's reload" else "the page's"});
        const tab = place.browser.current_context.?.browsing_context.?.id;
        if (user) try place.browser.reloadTraversable(tab) else try place.run("(location.reload(), '')");
        try untilAsked(place, "/framed.html", 2);
        try place.until("document.readyState === 'complete' && document.title === 'framed'");
        place.server.release("/two.html");
        try place.turns(8);
        try testing.expectEqual(@as(u32, 2), place.server.count("/framed.html"));
        try place.expect("history.length", "3");
    }
}

test "a frame's Back goes on when the tab's next page does not come" {
    const place = try frameGoesBack();
    defer place.stop();
    try place.run("(location.href = '/nothing.html')");
    for (0..500) |_| {
        if (place.server.answered("/nothing.html") > 0) break;
        try place.turns(1);
    } else return error.NeverAnswered;
    try place.turns(8);
    try place.expect("w.document.title", "here");
    place.server.release("/two.html");
    try untilShown(place, "two");
    try place.expect("location.pathname + ' ' + history.length", "/framed.html 3");
}
