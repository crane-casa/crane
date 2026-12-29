//! What the server is asked for when a user goes back to a page that is not kept (GitHub #2214).
//!
//! The page is made anew then, and what it had is in the HTTP cache: the page itself, its script, its style sheet, its picture, its frame, what
//! its scripts fetched before its load was over. A history shows what its user left, whatever the age of that (RFC 9111 section 6), so nothing
//! of it is asked for again but what said `no-store`. Crane asked for all of it, as for a click on a link, and its user saw another page.
//!
//! Chrome 160 and Firefox 162 ask for the same in each line here; Safari 27.3 has the page and its frame from the cache, and asks for what else
//! it has not in memory (wpt-results/lanes/cmds1/t43-backcache/evidence/backparts.txt).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const body = "<!doctype html><title>page</title><script src=/part.js></script><link rel=stylesheet href=/part.css><img src=/part.png><iframe src=/inner></iframe>" ++
    "<script>const all = [fetch('/early'), fetch('/explicit', { cache: 'no-cache' }), new Promise((r) => { const x = new XMLHttpRequest(); x.onload = r; x.open('GET', '/xhr'); x.send(); })];" ++
    "addEventListener('load', () => setTimeout(async () => { await Promise.all(all); await fetch('/late'); document.title = 'done'; }, 0))</script>";
const inner = "<!doctype html><script src=/inner.js></script>inner";
const picture = "<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/>";

/// The page and what it asks for, each with `headers`.
fn site(comptime headers: []const u8) [11]events.Page {
    return .{
        .{ "/page", body, headers },
        .{ "/part.js", "0", headers },
        .{ "/part.css", "p {}", "Content-Type: text/css\r\n" ++ headers },
        .{ "/part.png", picture, "Content-Type: image/svg+xml\r\n" ++ headers },
        .{ "/inner", inner, headers },
        .{ "/inner.js", "1", headers },
        .{ "/early", "early", headers },
        .{ "/explicit", "explicit", headers },
        .{ "/xhr", "xhr", headers },
        .{ "/late", "late", headers },
        .{ "/other", "<!doctype html><title>other</title>other", "" },
    };
}

const everything = "/early /explicit /inner /inner.js /late /page /part.css /part.js /part.png /xhr";

/// The paths that were asked for since the last call, each once, in the order of their letters.
fn asked(fx: *events.Fixture) ![]const u8 {
    const arena = fx.arena_state.allocator();
    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, try fx.site.takeAsked(arena), '\n');
    each: while (lines.next()) |line| {
        const path = line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len];
        for (paths.items) |known| if (std.mem.eql(u8, known, path)) continue :each;
        try paths.append(arena, path);
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return std.mem.join(arena, " ", paths.items);
}

/// The page has done all that it does, its fetch after its load too.
fn isDone(page: Tab) !void {
    try page.expect("done", "new Promise((r) => { const look = () => document.title === 'done' ? r('done') : setTimeout(look, 1); look(); })");
}

const Case = struct { name: []const u8, pages: *const [11]events.Page, back: []const u8 };

const cases = [_]Case{
    .{ .name = "no header", .pages = &site(""), .back = "/explicit /late" },
    .{ .name = "an ETag alone", .pages = &site("ETag: \"1\"\r\n"), .back = "/explicit /late" },
    .{ .name = "no-cache", .pages = &site("Cache-Control: no-cache\r\nETag: \"1\"\r\n"), .back = "/explicit /late" },
    .{ .name = "too old", .pages = &site("Cache-Control: max-age=0, private, must-revalidate\r\n"), .back = "/explicit /late" },
    .{ .name = "no-store", .pages = &site("Cache-Control: no-store\r\n"), .back = everything },
};

test "a page that a user goes back to is the one that they left, with what it asked for, and the server is asked for neither" {
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.name});
        var fx: events.Fixture = .{};
        try fx.start(.{ .back_forward_cache_size = 0 }, case.pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        try isDone(page);
        try testing.expectEqualStrings(everything, try asked(&fx));
        try page.go("/other");
        _ = try asked(&fx);
        try fx.goToEntry(-1);
        try isDone(page);
        try testing.expectEqualStrings(case.back, try asked(&fx));
        // It is an ordinary page from then on.
        _ = try page.ok("Page.reload", .{});
        try fx.settle();
        try isDone(page);
        try testing.expectEqualStrings(everything, try asked(&fx));
        // A click on a link to it shows what the server says now.
        try page.go("/other");
        _ = try asked(&fx);
        try page.go("/page");
        try isDone(page);
        try testing.expectEqualStrings(everything, try asked(&fx));
    }
}
