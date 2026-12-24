//! What a page writes into its own entry of the history as it is left, by
//! history.replaceState() in its pagehide, its visibilitychange or its pageswap:
//! the entry has it when the user comes back (GitHub #1006).
//!
//! By the letter of HTML's "finalize a same-document navigation" step 2 it is lost,
//! for the next page's entry is the active one by then. Chrome 160 and Firefox 162
//! keep it, and lose it to a reload and to location.replace() alone
//! (wpt-results/lanes/str652/975-evidence/leaving-state.txt, leaving-reload.txt). An
//! entry that the page adds then is not listed: there HTML is followed
//! (docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");
const Place = places.Place;

fn page(comptime path: []const u8, comptime title: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = path, .content_type = "text/html", .body = "<!doctype html><title>" ++ title ++ "</title>" ++ body };
}

const leads_on = "<a href=/c>x</a><form action=/c method=post></form>";

const routes = [_]http.Route{
    page("/a", "a", ""),
    page("/b", "b", leads_on),
    page("/b?r", "b", leads_on),
    page("/c", "c", ""),
    page("/framed", "framed", "<iframe src=/in></iframe>"),
    page("/in", "in", ""),
    page("/in?r", "in", ""),
    page("/next", "next", ""),
};

/// What the page does as it is left, and what it is at when it comes back: its
/// address, its state, and how many entries more the history has than before.
const Writes = struct { []const u8, []const u8 };

const writes = [_]Writes{
    .{ "history.replaceState('kept', '')", " kept" },
    .{ "history.replaceState('kept', '', location.pathname + '?r')", "?r kept" },
    // It adds one, and writes into that.
    .{ "history.pushState('added', '', location.pathname + '?p'); history.replaceState('more', '')", " null" },
    // It writes into its own, and adds one then.
    .{ "history.replaceState('kept', ''); history.pushState('added', '', location.pathname + '?p')", " kept" },
};

const events = [_][]const u8{ "pagehide", "visibilitychange", "pageswap" };

/// How the page is left.
const Leaves = union(enum) {
    /// By a script of the tab's, `w` being the window of the page.
    script: []const u8,
    /// By an address of the user's, or his Back.
    address,
    back,
};

fn run(place: Place, comptime form: []const u8, args: anytype) !void {
    const script = try std.fmt.allocPrint(testing.allocator, form, args);
    defer testing.allocator.free(script);
    try place.run(script);
}

fn until(place: Place, comptime form: []const u8, args: anytype) !void {
    const condition = try std.fmt.allocPrint(testing.allocator, form, args);
    defer testing.allocator.free(condition);
    try place.until(condition);
}

fn go(place: Place, path: []const u8) !void {
    try run(place, "(location.href = '{s}')", .{path});
    try until(place, "location.pathname === '{s}' && document.readyState === 'complete'", .{path});
    // Out of the load event's task.
    try place.turns(1);
}

fn traverse(place: Place, delta: i32) !void {
    try testing.expect(try place.browser.traverseHistoryByDelta(place.browser.current_context.?.browsing_context.?.id, delta));
}

const Case = struct {
    /// The page, and the window in it that writes: the page's own, or its frame's.
    path: []const u8 = "/b",
    window: []const u8 = "window",
    event: []const u8 = "pagehide",
    writes: Writes = writes[0],
    leaves: Leaves = .{ .script = "location.href = '/c'" },
};

/// One case, in a tab that has shown something: what it came to is told into `out`
/// when it is not what was to come.
fn runCase(place: Place, case: Case, out: *std.ArrayList(u8)) !void {
    const does, const comes_back = case.writes;
    try go(place, "/a");
    try go(place, case.path);
    const length = try place.ask("history.length");
    defer testing.allocator.free(length);
    const read = try std.fmt.allocPrint(testing.allocator, "(w => w.location.pathname + w.location.search + ' ' + w.history.state + ', ' + (history.length - {s}) + ' more')({s})", .{ length, case.window });
    defer testing.allocator.free(read);
    try run(place, "((w, event) => {{ (event === 'visibilitychange' ? w.document : w).addEventListener(event, () => {{ if (event !== 'visibilitychange' || w.document.visibilityState === 'hidden') w.eval({f}) }}); return '' }})({s}, '{s}')", .{ std.json.fmt(does, .{}), case.window, case.event });
    // Whether the frame alone goes: the tab stays.
    const frame_goes = case.leaves == .script and std.mem.startsWith(u8, case.leaves.script, "w.");
    switch (case.leaves) {
        .script => |script| try run(place, "(w => {{ {s}; return '' }})({s})", .{ script, case.window }),
        .address => _ = try place.browser.navigateNavigable(place.browser.current_context.?.browsing_context.?.id, places.origin ++ "/c", .{}),
        .back => try traverse(place, -1),
    }
    if (frame_goes) {
        try until(place, "{s}.document.title === 'next' && {s}.document.readyState === 'complete'", .{ case.window, case.window });
    } else try until(place, "document.title === '{s}' && document.readyState === 'complete'", .{if (case.leaves == .back) "a" else "c"});
    try place.turns(4);
    try traverse(place, if (case.leaves == .back) 1 else -1);
    try until(place, "location.pathname === '{s}' && document.readyState === 'complete'", .{case.path});
    if (!std.mem.eql(u8, case.window, "window")) try until(place, "{s}.document.title === 'in' && {s}.document.readyState === 'complete'", .{ case.window, case.window });
    try place.turns(2);
    const is = try place.ask(read);
    defer testing.allocator.free(is);
    const wants = try std.fmt.allocPrint(testing.allocator, "{s}{s}, {d} more", .{ if (std.mem.eql(u8, case.window, "window")) case.path else "/in", comes_back, @intFromBool(case.leaves != .back) });
    defer testing.allocator.free(wants);
    if (!std.mem.eql(u8, is, wants)) try out.print(testing.allocator, "{s} in the {s} of {s}: {s}\n   left by {s}\n   wants {s}\n   is    {s}\n", .{ case.event, case.window, case.path, does, switch (case.leaves) {
        .script => |script| script,
        else => |by| @tagName(by),
    }, wants, is });
}

/// The cases in one tab, with the back/forward cache and without it.
fn runCases(cases: []const Case) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for ([_]usize{ 0, 3 }) |cache| {
        try out.print(testing.allocator, "{s}", .{if (cache == 0) "" else "-- with the back/forward cache\n"});
        const place = try Place.startWith(&routes, false, .{ .back_forward_cache_size = cache });
        defer place.stop();
        try place.show("/a");
        for (cases) |case| {
            errdefer std.debug.print("{s}: {s}, left by {any}\n", .{ case.event, case.writes[0], case.leaves });
            try runCase(place, case, &out);
        }
    }
    try testing.expectEqualStrings("-- with the back/forward cache\n", out.items);
}

test "what a page writes into its own entry in its pagehide, its visibilitychange and its pageswap is there when the user comes back; an entry that it adds then is not" {
    var cases: [events.len * writes.len]Case = undefined;
    for (events, 0..) |event, e| for (writes, 0..) |what, i| {
        cases[e * writes.len + i] = .{ .event = event, .writes = what };
    };
    try runCases(&cases);
}

test "so it is however the page is left: by the user's address, a link, a form and a Back" {
    const ways = [_]Leaves{ .address, .{ .script = "document.querySelector('a').click()" }, .{ .script = "document.forms[0].submit()" }, .back };
    var cases: [ways.len * writes.len]Case = undefined;
    for (ways, 0..) |leaves, w| for (writes, 0..) |what, i| {
        cases[w * writes.len + i] = .{ .leaves = leaves, .writes = what };
    };
    try runCases(&cases);
}

test "so it is for a frame, whether it goes itself or the page that it is in is left" {
    const ways = [_]Leaves{ .{ .script = "w.location.href = '/next'" }, .{ .script = "location.href = '/c'" }, .back };
    var cases: [ways.len * writes.len]Case = undefined;
    for (ways, 0..) |leaves, w| for (writes, 0..) |what, i| {
        cases[w * writes.len + i] = .{ .path = "/framed", .window = "frames[0]", .leaves = leaves, .writes = what };
    };
    try runCases(&cases);
}

test "a reload and location.replace() lose it, as in the browsers" {
    const place = try Place.start(&routes, false);
    defer place.stop();
    try place.show("/a");
    try go(place, "/b");
    try place.run("(old = true, addEventListener('pagehide', () => history.replaceState('kept', '')), location.reload(), '')");
    try place.until("!window.old && document.title === 'b' && document.readyState === 'complete'");
    try place.expect("history.state + ' ' + history.length", "null 2");
    try place.run("(addEventListener('pagehide', () => history.replaceState('kept', '')), location.replace('/c'), '')");
    try place.until("document.title === 'c' && document.readyState === 'complete'");
    // The entry is the next page's by then, and stays it.
    try place.expect("[location.pathname, navigation.currentEntry.url.slice(location.origin.length), history.state, history.length].join(' ')", "/c /c  2");
    try traverse(place, -1);
    try place.until("document.title === 'a'");
}
