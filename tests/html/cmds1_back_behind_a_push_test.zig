//! A page adds an entry to its history without another document, by pushState() or by a place in the page, and the browser's own side goes back
//! before the page has a task between: its Back button, or an entry of its list. The entry is there for all who ask, and its step comes with the
//! page's next task (HTML 7.4.2.3.3, "finalize a same-document navigation"). The browser took the tab to be at the step before it still, and
//! went nowhere. In Chrome, Firefox and Safari the user is back.

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

const routes = [_]http.Route{
    .{ .path = "/framed.html", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe></iframe>" },
    .{ .path = "/one.html", .content_type = "text/html", .body = "<!doctype html><title>one</title>" },
    .{ .path = "/two.html", .content_type = "text/html", .body = "<!doctype html><title>two</title><p id=there>" },
};

const Back = enum { button, listed };

/// The browser goes one back from the entry that the page has just added.
fn goBack(place: Place, how: Back, entry: u64) !void {
    const tab = place.browser.current_context.?.browsing_context.?.id;
    try testing.expect(switch (how) {
        .button => try place.browser.traverseHistoryByDelta(tab, -1),
        .listed => try place.browser.traverseHistoryToEntry(tab, entry),
    });
}

/// The id of the entry that the tab is at.
fn current(place: Place) !u64 {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const history = try place.browser.navigationHistory(place.browser.current_context.?.browsing_context.?.id, arena.allocator());
    return history.entries[history.current].id;
}

test "the browser's Back goes back from an entry that the page has only just added" {
    for ([_]bool{ false, true }) |frame| for ([_]Back{ .button, .listed }) |how| for ([_][]const u8{ "w.history.pushState('added', '', '?added')", "(w.location.hash = 'there')", "(w.history.pushState(1, '', '?1'), w.history.replaceState(2, '', '?2'))" }) |adds| {
        const place = try Place.startWith(&routes, frame, .{});
        defer place.stop();
        errdefer std.debug.print("{s}, {s}: {t}\n", .{ place.window, adds, how });
        try place.show("/one.html");
        try place.run("(w.location.href = '/two.html')");
        try place.until("w.document.title === 'two' && w.document.readyState === 'complete'");
        try place.turns(3);
        const entry = try current(place);
        const script = try std.fmt.allocPrint(testing.allocator, "({s}, '')", .{adds});
        defer testing.allocator.free(script);
        try place.run(script);
        try testing.expect(try place.holds("w.location.href !== w.origin + '/two.html'"));
        // (A step to a place in the page has a popstate of its own by now.)
        try place.run("(w.addEventListener('popstate', e => w.back = String(e.state)), '')");
        try goBack(place, how, entry);
        try place.until("w.location.href === w.origin + '/two.html' && w.back === 'null'");
        // It is no further back, and the added one is ahead.
        try place.turns(3);
        try testing.expect(try place.holds("w.document.title === 'two'"));
        try testing.expectEqual(entry, try current(place));
    };
}

test "Back twice at once, behind an entry that the page has only just added, is two entries back" {
    for ([_]bool{ false, true }) |frame| for ([_]Back{ .button, .listed }) |how| {
        const place = try Place.startWith(&routes, frame, .{});
        defer place.stop();
        errdefer std.debug.print("{s}: {t}\n", .{ place.window, how });
        try place.show("/one.html");
        const one = try current(place);
        try place.run("(w.location.href = '/two.html')");
        try place.until("w.document.title === 'two' && w.document.readyState === 'complete'");
        try place.turns(3);
        const two = try current(place);
        try place.run("(w.history.pushState('added', '', '?added'), '')");
        try goBack(place, how, two);
        try goBack(place, how, one);
        try place.until("w.document.title === 'one' && w.document.readyState === 'complete'");
        try place.turns(3);
        try testing.expect(try place.holds("w.location.pathname + w.location.search === '/one.html'"));
        try testing.expectEqual(one, try current(place));
    };
}
