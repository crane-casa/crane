//! What the browser's own side has of a tab's history when a script of the page has just added to it, before the page has a task between
//! (GitHub #2449): the list has all that was added, and an entry of it leads there, as they do a moment later. HTML lists such an entry in
//! parallel (7.4.2.3.3, "finalize a same-document navigation"), behind no task of the page's. A client that asked for the history right after
//! an evaluate() with two pushState()s had neither of them, or was told that there is no such entry.

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;
const Entry = @import("browser").Browser.NavigationHistoryEntry;

const routes = [_]http.Route{
    .{ .path = "/framed.html", .content_type = "text/html", .body = "<!doctype html><title>framed</title><iframe></iframe>" },
    .{ .path = "/one.html", .content_type = "text/html", .body = "<!doctype html><title>one</title>" },
    .{ .path = "/two.html", .content_type = "text/html", .body = "<!doctype html><title>two</title><p id=there>" },
};

const two_more = "(w.history.pushState(1, '', '?1'), w.history.pushState(2, '', '?2'), '')";

const List = struct { entries: []const Entry, current: usize };

fn tabOf(place: Place) u64 {
    return place.browser.current_context.?.browsing_context.?.id;
}

/// The tab's list, as a client has it.
fn list(place: Place, arena: std.mem.Allocator) !List {
    const history = try place.browser.navigationHistory(tabOf(place), arena);
    return .{ .entries = history.entries, .current = history.current };
}

/// A tab, or a frame of one, that came to /two.html from /one.html.
fn arrive(frame: bool) !Place {
    const place = try Place.startWith(&routes, frame, .{});
    errdefer place.stop();
    try place.show("/one.html");
    try place.run("(w.location.href = '/two.html')");
    try place.until("w.document.title === 'two' && w.document.readyState === 'complete'");
    try place.turns(3);
    return place;
}

test "the history that the browser lists has all that the page has just added to it" {
    for ([_]bool{ false, true }) |frame| for ([_][]const u8{
        two_more,
        "((w.location.hash = 'there'), '')",
        "(w.history.replaceState(1, '', '?1'), '')",
        "(w.history.pushState(1, '', '?1'), w.history.replaceState(2, '', '?2'), w.history.pushState(3, '', '?3'), '')",
        "(w.history.replaceState(1, '', '?1'), w.history.pushState(2, '', '?2'), w.document.title = 'other', '')",
        // More than a history keeps.
        "(Array.from({ length: 150 }, (_, i) => w.history.pushState(i, '', '?' + i)), '')",
    }) |adds| for ([_]bool{ false, true }) |some_ahead| {
        const place = try arrive(frame);
        defer place.stop();
        errdefer std.debug.print("{s}, {s}, with entries ahead: {}\n", .{ place.window, adds, some_ahead });
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        if (some_ahead) {
            try place.run("(w.addEventListener('popstate', () => w.back = true), " ++ two_more[1 .. two_more.len - 1] ++ ")");
            try place.turns(3);
            try testing.expect(try place.browser.traverseHistoryByDelta(tabOf(place), -2));
            try place.until("w.back === true");
            try place.turns(3);
        }
        const before = try list(place, arena.allocator());
        try place.run(adds);
        const now = try list(place, arena.allocator());
        try testing.expect(try place.holds("w.location.href !== w.origin + '/two.html'"));
        try place.turns(3);
        const after = try list(place, arena.allocator());
        try testing.expectEqualDeep(after, now);
        if (std.mem.indexOf(u8, adds, "pushState") != null) try testing.expect(before.current < after.current);
    };
}

test "an entry that the page has only just added is one that the browser goes to" {
    for ([_]bool{ false, true }) |frame| for ([_]bool{ false, true }) |by_its_button| {
        const place = try arrive(frame);
        defer place.stop();
        errdefer std.debug.print("{s}, by the button: {}\n", .{ place.window, by_its_button });
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        try place.run("(w.addEventListener('popstate', e => w.back = String(e.state)), '')");
        try place.run(two_more);
        const now = try list(place, arena.allocator());
        const tab = tabOf(place);
        try testing.expect(if (by_its_button) try place.browser.traverseHistoryByDelta(tab, -1) else try place.browser.traverseHistoryToEntry(tab, now.entries[now.entries.len - 2].id));
        try place.until("w.location.search === '?1' && w.back === '1'");
        try place.turns(3);
        const after = try list(place, arena.allocator());
        try testing.expectEqualDeep(now.entries, after.entries);
        try testing.expectEqual(now.current - 1, after.current);
    };
}

test "the way from entry to entry that the page has only just added counts from where it leads" {
    const place = try arrive(false);
    defer place.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const tab = tabOf(place);
    try place.run(two_more);
    const now = try list(place, arena.allocator());
    // To the first of the two, and one back from there: the page as it came.
    try testing.expect(try place.browser.traverseHistoryToEntry(tab, now.entries[now.current - 1].id));
    try testing.expect(try place.browser.traverseHistoryByDelta(tab, -1));
    try place.until("location.search === ''");
    try place.turns(3);
    try testing.expect(try place.holds("document.title === 'two' && navigation.currentEntry.index === 1"));
    try place.run(two_more);
    const again = try list(place, arena.allocator());
    // Those of before are gone, and the one that is shown is where the tab is.
    try testing.expect(!try place.browser.traverseHistoryToEntry(tab, now.entries[now.current].id));
    try testing.expect(try place.browser.traverseHistoryToEntry(tab, again.entries[again.current].id));
    try place.turns(5);
    try testing.expect(try place.holds("location.search === '?2'"));
    try testing.expectEqualDeep(again, try list(place, arena.allocator()));
}
