//! A declarative refresh (`<meta http-equiv=refresh>`, the Refresh header) that
//! comes due while its document is on its way to another page does nothing
//! (GitHub #962).
//!
//! HTML's "shared declarative refresh steps" navigate when the time has passed
//! (step 13), which ends the navigation in flight: the page that the user's click
//! had asked for was lost to a refresh of the page that he was leaving. Chrome
//! 160, Firefox 162 and Safari 27.3 go to the click's page (wpt-results/lanes/
//! str652/942-evidence/pairs.txt, pairs-safari.txt; [ruling str652-64],
//! docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

/// A page whose refresh is due as soon as its load is over, and that asks for
/// something of its own in its load event. `w.late` is set by a timer that was
/// set after the refresh's.
fn page(comptime refresh: []const u8, comptime ask: []const u8) []const u8 {
    return "<!doctype html><title>refreshes</title><meta http-equiv=refresh content='" ++ refresh ++ "'><script>onload = () => { " ++ ask ++
        "; setTimeout(() => setTimeout(() => { late = true }, 30), 0) }</script><form action=/held.html></form>";
}

const routes = [_]http.Route{
    .{ .path = "/first.html", .content_type = "text/html", .body = "<!doctype html><title>first</title>" },
    .{ .path = "/framed.html", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe></iframe>" },
    .{ .path = "/reloads.html", .content_type = "text/html", .body = page("0", "location.href = '/held.html'") },
    .{ .path = "/goes.html", .content_type = "text/html", .body = page("0;url=/next.html", "location.href = '/held.html'") },
    .{ .path = "/submits.html", .content_type = "text/html", .body = page("0;url=/next.html", "document.forms[0].submit()") },
    .{ .path = "/alone.html", .content_type = "text/html", .body = page("0;url=/next.html", "0") },
    .{ .path = "/next.html", .content_type = "text/html", .body = "<!doctype html><title>next</title>" },
    .{ .path = "/held.html", .content_type = "text/html", .body = "<!doctype html><title>held</title>", .held = true },
    .{ .path = "/held.html?", .content_type = "text/html", .body = "<!doctype html><title>held</title>", .held = true },
};

test "a refresh that comes due does not take the place of the page that is on its way" {
    for ([_]bool{ false, true }) |frame| for ([_][]const u8{ "/reloads.html", "/goes.html", "/submits.html" }) |path| {
        const place = try Place.start(&routes, frame);
        defer place.stop();
        errdefer std.debug.print("{s} ({s})\n", .{ path, place.window });
        // Asked for by a script: a load of the host's own waits until nothing is
        // on its way any more.
        if (!frame) try place.show("/first.html");
        const script = try std.fmt.allocPrint(testing.allocator, "({s} = '{s}')", .{ if (frame) "document.querySelector('iframe').src" else "location.href", path });
        defer testing.allocator.free(script);
        try place.run(script);
        try place.until("w.late === true");
        try place.turns(3);
        place.server.release("/held.html");
        place.server.release("/held.html?");
        try place.until("w.document.title === 'held' && w.document.readyState === 'complete'");
        try testing.expectEqual(@as(u32, 0), place.server.count("/next.html"));
        try testing.expectEqual(@as(u32, 1), place.server.count(path));
    };
}

test "a refresh with nothing on its way goes where it says" {
    const place = try Place.start(&routes, false);
    defer place.stop();
    try place.browser.navigate(places.origin ++ "/alone.html", .window);
    try place.until("w.document.title === 'next'");
}
