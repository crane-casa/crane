//! What a page that the back/forward cache shows again asks for as it is shown,
//! and what the page that is left asks for as it goes (GitHub #975).
//!
//! The Back is over for the tab once its page is the one that is shown: what that
//! page asks for in its popstate and its pageshow is asked for by the page that is
//! there, as a page asks that a Back has loaded. So it is in Chrome 160, whoever
//! went back (wpt-results/lanes/str652/975-evidence/restored.txt), where an entry
//! that the page before it adds while it is left is in no history either.

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

fn page(comptime name: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = "/" ++ name, .content_type = "text/html", .body = "<!doctype html><title>" ++ name ++ "</title>" ++ body };
}

const routes = [_]http.Route{ page("a", ""), page("b", ""), page("c", ""), page("framed", "<iframe src=/inner></iframe>"), page("inner", ""), page("next", "") };

fn go(place: Place, comptime name: []const u8) !void {
    try place.run("(location.href = '/" ++ name ++ "')");
    try place.until("document.title === '" ++ name ++ "' && document.readyState === 'complete'");
    // Out of the load event's task.
    try place.turns(1);
}

/// Back, by the user or by the page, and until nothing comes any more.
fn back(place: Place, by_user: bool) !void {
    if (by_user) {
        try testing.expect(try place.browser.traverseHistoryByDelta(place.browser.current_context.?.browsing_context.?.id, -1));
    } else try place.run("(history.back(), '')");
}

const where = "location.href.slice(location.origin.length) + ' of ' + history.length";

test "a page that the back/forward cache shows again goes where its pageshow sends it" {
    const Case = struct { does: []const u8, ends: []const u8, asked: ?struct { []const u8, u32 } = null };
    const cases = [_]Case{
        .{ .does = "location.href = '/c'", .ends = "/c of 2", .asked = .{ "/c", 1 } },
        .{ .does = "navigation.navigate('/c').finished.catch(() => {})", .ends = "/c of 2", .asked = .{ "/c", 1 } },
        .{ .does = "history.pushState(1, '', '/a?2')", .ends = "/a?2 of 2" },
        .{ .does = "location.hash = 'x'", .ends = "/a#x of 2" },
        .{ .does = "location.reload()", .ends = "/a of 2", .asked = .{ "/a", 2 } },
        .{ .does = "history.go(0)", .ends = "/a of 2", .asked = .{ "/a", 2 } },
        // The page that was left is one forward still.
        .{ .does = "history.forward()", .ends = "/b of 2", .asked = .{ "/b", 1 } },
    };
    for (cases) |case| for ([_]bool{ true, false }) |by_user| {
        const place = try Place.start(&routes, false);
        defer place.stop();
        errdefer std.debug.print("Back by the {s}; the page: {s}\n", .{ if (by_user) "user" else "page", case.does });
        try place.show("/a");
        const listens = try std.fmt.allocPrint(testing.allocator, "(addEventListener('pageshow', e => {{ if (e.persisted) {{ sessionStorage.shown = (+sessionStorage.shown || 0) + 1; {s} }} }}), '')", .{case.does});
        defer testing.allocator.free(listens);
        try place.run(listens);
        try go(place, "b");
        try back(place, by_user);
        try place.until("sessionStorage.shown === '1'");
        try place.turns(12);
        try place.until("document.readyState === 'complete'");
        try place.expect(where, case.ends);
        if (case.asked) |asked| {
            const path, const times = asked;
            try testing.expectEqual(times, place.server.count(path));
        }
        try place.expect("sessionStorage.shown", "1");
    };
}

test "a page that comes back at another of its entries goes where its popstate sends it" {
    for ([_]bool{ true, false }) |by_user| {
        const place = try Place.start(&routes, false);
        defer place.stop();
        errdefer std.debug.print("Back by the {s}\n", .{if (by_user) "user" else "page"});
        try place.show("/a");
        try place.run("(onpopstate = () => { location.href = '/c' }, history.pushState(1, '', '/a?2'), '')");
        try go(place, "b");
        if (by_user) {
            try testing.expect(try place.browser.traverseHistoryByDelta(place.browser.current_context.?.browsing_context.?.id, -2));
        } else try place.run("(history.go(-2), '')");
        try place.until("document.title === 'c'");
        try place.turns(8);
        try place.expect(where, "/c of 2");
    }
}

test "a frame of a page that is shown again goes where its pageshow sends it, and so does the tab" {
    for ([_]bool{ true, false }) |tab| {
        const place = try Place.start(&routes, false);
        defer place.stop();
        errdefer std.debug.print("{s} goes\n", .{if (tab) "the tab" else "the frame"});
        try place.show("/framed");
        try place.run(if (tab)
            "(frames[0].addEventListener('pageshow', e => { if (e.persisted) location.href = '/next' }), '')"
        else
            "(frames[0].addEventListener('pageshow', e => { if (e.persisted) frames[0].location.href = '/next' }), '')");
        try go(place, "b");
        try back(place, true);
        if (tab) {
            try place.until("document.title === 'next'");
        } else try place.until("document.title === 'framed' && frames[0].document.title === 'next'");
        try testing.expectEqual(@as(u32, 1), place.server.count("/next"));
    }
}

test "an entry that a page adds while the tab leaves it for a page that is shown again is in no history" {
    for ([_][]const u8{ "pagehide", "visibilitychange", "pageswap" }) |event| for ([_]bool{ true, false }) |by_user| {
        const place = try Place.start(&routes, false);
        defer place.stop();
        errdefer std.debug.print("{s}, Back by the {s}\n", .{ event, if (by_user) "user" else "page" });
        try place.show("/a");
        try place.run("(addEventListener('pageshow', e => { shown = e.persisted }), '')");
        try go(place, "b");
        const adds = try std.fmt.allocPrint(testing.allocator, "(addEventListener('{s}', () => {{ if (document.visibilityState === 'hidden' || '{s}' !== 'visibilitychange') history.pushState(1, '', '/b?2') }}), '')", .{ event, event });
        defer testing.allocator.free(adds);
        try place.run(adds);
        try back(place, by_user);
        try place.until("window.shown === true");
        try place.turns(12);
        try place.expect(where, "/a of 2");
        // One forward is the page that was left, at its own entry.
        try testing.expect(try place.browser.traverseHistoryByDelta(place.browser.current_context.?.browsing_context.?.id, 1));
        try place.until("document.title === 'b'");
        try place.expect("location.pathname + location.search + ' ' + history.state", "/b null");
    };
}

test "what a page, and a frame of it, write into their own entries as the tab leaves them for a page that is shown again is there when they come back" {
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "b", "window", "/b?r kept false" },
        .{ "framed", "frames[0]", "/inner?r kept false" },
    }) |case| for ([_][]const u8{ "pagehide", "visibilitychange", "pageswap" }) |event| {
        const name, const window, const comes_back = case;
        // A frame hears no pageswap when its page is left.
        if (std.mem.eql(u8, event, "pageswap") and !std.mem.eql(u8, name, "b")) continue;
        const place = try Place.start(&routes, false);
        defer place.stop();
        errdefer std.debug.print("{s} of {s}\n", .{ event, window });
        try place.show("/a");
        if (std.mem.eql(u8, name, "b")) try go(place, "b") else try go(place, "framed");
        const writes = try std.fmt.allocPrint(testing.allocator,
            \\((w, on) => {{
            \\  const path = w.location.pathname;
            \\  on.addEventListener('{s}', () => {{ if (w.document.visibilityState === 'hidden' || '{s}' !== 'visibilitychange') w.history.replaceState('kept', '', path + '?r') }});
            \\  w.addEventListener('popstate', () => {{ w.popped = true }});
            \\  return '';
            \\}})({s}, '{s}' === 'visibilitychange' ? {s}.document : {s})
        , .{ event, event, window, event, window, window });
        defer testing.allocator.free(writes);
        try place.run(writes);
        try back(place, true);
        try place.until("document.title === 'a'");
        try place.turns(12);
        try place.expect(where, "/a of 2");
        try testing.expect(try place.browser.traverseHistoryByDelta(place.browser.current_context.?.browsing_context.?.id, 1));
        const shown = try std.fmt.allocPrint(testing.allocator, "document.title === '{s}'", .{name});
        defer testing.allocator.free(shown);
        try place.until(shown);
        try place.turns(4);
        const reads = try std.fmt.allocPrint(testing.allocator, "(w => w.location.pathname + w.location.search + ' ' + w.history.state + ' ' + !!w.popped)({s})", .{window});
        defer testing.allocator.free(reads);
        try place.expect(reads, comes_back);
    };
}

test "an entry that a frame adds while the tab leaves its page is in no history, whether the page is kept or not" {
    for ([_]usize{ 2, 0 }) |cache| for ([_]bool{ true, false }) |goes_back| {
        const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = cache });
        defer place.stop();
        errdefer std.debug.print("{s} from a page that is {s}\n", .{ if (goes_back) "Back" else "an address", if (cache == 0) "not kept" else "kept" });
        try place.show("/a");
        const tab = place.browser.current_context.?.browsing_context.?.id;
        try go(place, "framed");
        try place.run("(frames[0].addEventListener('pagehide', () => frames[0].history.pushState(1, '', '/inner?2')), '')");
        if (goes_back) {
            try testing.expect(try place.browser.traverseHistoryByDelta(tab, -1));
            try place.until("document.title === 'a' && document.readyState === 'complete'");
            try place.turns(12);
            try place.expect(where, "/a of 2");
            try testing.expect(try place.browser.traverseHistoryByDelta(tab, 1));
        } else {
            try go(place, "next");
            try place.turns(12);
            try place.expect(where, "/next of 3");
            // One step back is the page that was left.
            try testing.expect(try place.browser.traverseHistoryByDelta(tab, -1));
        }
        try place.until("document.title === 'framed' && document.readyState === 'complete'");
        try place.turns(4);
        try place.expect("frames[0].location.pathname + frames[0].location.search", "/inner");
    };
}
