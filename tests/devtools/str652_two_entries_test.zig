//! Page.navigateToHistoryEntry while something is on its way (GitHub #984): the
//! tab ends at the entry that was asked for last, what was on its way ends, and the
//! client hears that it was cancelled. Two entries in a row were two traversals,
//! each by its distance from the page that was shown, and the two were added up.
//!
//! The lists are Chrome for Testing 160.0.8195.19's, headless, over one raw CDP
//! session (wpt-results/lanes/str652/984-evidence/entries.txt).

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

fn page(comptime name: []const u8) events.Page {
    return .{ "/" ++ name, "<!doctype html><title>" ++ name ++ "</title>" ++ name, events.asked_again };
}

const pages = [_]events.Page{ page("1"), page("2"), page("3"), page("4"), page("5") };

/// A tab at /4, with /1 to /3 behind it.
fn start(f: *Fixture) !void {
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    errdefer f.stop();
    try f.enable();
    _ = try f.call("Network.enable", "{}");
    for ([_][]const u8{ "/1", "/2", "/3", "/4" }) |path| try f.navigate(path);
    try testing.expectEqualStrings("/1 1, /2 2, /3 3, */4 4", try f.history());
    try f.skip();
    _ = try f.site.takeAsked(f.arena_state.allocator());
}

/// The id of `path`'s entry in the tab's history.
fn entryOf(f: *Fixture, path: []const u8) !i64 {
    const answer = try f.call("Page.getNavigationHistory", "{}");
    for (answer.object.get("entries").?.array.items) |entry| {
        if (std.mem.eql(u8, f.path(entry.object.get("url").?.string), path)) return entry.object.get("id").?.integer;
    }
    return error.NoEntry;
}

/// Page.navigateToHistoryEntry to `entry`, sent.
fn goTo(f: *Fixture, entry: i64) !i64 {
    return f.rec.send("Page.navigateToHistoryEntry", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"entryId\":{d}}}", .{entry}), f.session);
}

/// The requests since the last call, a reload's with the cache header that it has.
fn asked(f: *Fixture) ![]const u8 {
    const all = try f.site.takeAsked(f.arena_state.allocator());
    std.mem.replaceScalar(u8, all, '\n', ' ');
    return std.mem.trimEnd(u8, all, " ");
}

const loading: Fixture.Only = .{ .methods = &.{ "frameStarted", "frameNavigated", "frameStopped", "loadingFailed Document" } };

const Case = struct {
    /// What is on its way, and its page's path, whose answer waits.
    first: []const u8,
    held: []const u8,
    /// The entry that is asked for then.
    entry: []const u8,
    /// What the client hears, and where the tab is.
    hears: []const u8,
    history: []const u8,
    asked: []const u8,
};

test "an entry of the history takes the place of what is on its way: another entry, the page's own Back, a reload, an address" {
    for ([_]Case{
        .{
            .first = "/3",
            .held = "/3",
            .entry = "/2",
            .hears =
            \\frameStartedNavigating historyDifferentDocument F1 L5 /3
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating historyDifferentDocument F1 L6 /2
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L6 /2
            \\frameStoppedLoading F1
            ,
            .history = "/1 1, */2 2, /3 3, /4 4",
            .asked = "/3 /2",
        },
        // The page that is shown: it stays, and nothing is loaded.
        .{
            .first = "/3",
            .held = "/3",
            .entry = "/4",
            .hears =
            \\frameStartedNavigating historyDifferentDocument F1 L5 /3
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStoppedLoading F1
            ,
            .history = "/1 1, /2 2, /3 3, */4 4",
            .asked = "/3",
        },
        .{
            .first = "history.back()",
            .held = "/3",
            .entry = "/1",
            .hears =
            \\frameStartedNavigating historyDifferentDocument F1 L5 /3
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating historyDifferentDocument F1 L6 /1
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L6 /1
            \\frameStoppedLoading F1
            ,
            .history = "*/1 1, /2 2, /3 3, /4 4",
            .asked = "/3 /1",
        },
        .{
            .first = "Page.reload",
            .held = "/4",
            .entry = "/3",
            .hears =
            \\frameStartedNavigating reload F1 L5 /4
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating historyDifferentDocument F1 L6 /3
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L6 /3
            \\frameStoppedLoading F1
            ,
            .history = "/1 1, /2 2, */3 3, /4 4",
            .asked = "/4 cache-control: max-age=0 /3",
        },
        .{
            .first = "/5",
            .held = "/5",
            .entry = "/3",
            .hears =
            \\frameStartedNavigating differentDocument F1 L5 /5
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating historyDifferentDocument F1 L6 /3
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L6 /3
            \\frameStoppedLoading F1
            ,
            .history = "/1 1, /2 2, */3 3, /4 4",
            .asked = "/5 /3",
        },
    }) |case| {
        var f: Fixture = .{};
        try start(&f);
        defer f.stop();
        errdefer std.debug.print("{s}, and then the entry of {s}\n", .{ case.first, case.entry });
        f.site.hold(case.held);
        if (std.mem.eql(u8, case.first, "history.back()")) {
            _ = try f.evaluate("history.back(), ''");
        } else if (std.mem.eql(u8, case.first, "Page.reload")) {
            _ = try f.rec.send("Page.reload", "{}", f.session);
        } else if (std.mem.eql(u8, case.first, "/5")) {
            _ = try f.rec.send("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/5\"}}", .{f.origin}), f.session);
        } else _ = try f.rec.result(try goTo(&f, try entryOf(&f, case.first)));
        try testing.expect(f.site.awaitHeld());
        _ = try f.rec.result(try goTo(&f, try entryOf(&f, case.entry)));
        // It does not wait for the page that is held.
        try f.settle();
        try f.expectHeard(case.hears, loading);
        try testing.expectEqualStrings(case.history, try f.history());
        f.site.letGo();
        try f.settle();
        try testing.expectEqualStrings(case.history, try f.history());
        try testing.expectEqualStrings(case.asked, try asked(&f));
    }
}

test "two entries asked for one right behind the other: the tab ends at the second" {
    for ([_]struct { []const u8, []const u8 }{ .{ "/2", "/1 1, */2 2, /3 3, /4 4" }, .{ "/4", "/1 1, /2 2, /3 3, */4 4" }, .{ "/3", "/1 1, /2 2, */3 3, /4 4" } }) |case| {
        const second, const history = case;
        var f: Fixture = .{};
        try start(&f);
        defer f.stop();
        const entries = [_]i64{ try entryOf(&f, "/3"), try entryOf(&f, second) };
        // Both are sent before either is answered.
        const one = try goTo(&f, entries[0]);
        const two = try goTo(&f, entries[1]);
        _ = try f.rec.result(one);
        _ = try f.rec.result(two);
        try f.settle();
        try testing.expectEqualStrings(history, try f.history());
    }
}

test "the entry that is on its way already is loaded once" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    const entry = try entryOf(&f, "/3");
    f.site.hold("/3");
    _ = try f.rec.result(try goTo(&f, entry));
    try testing.expect(f.site.awaitHeld());
    _ = try f.rec.result(try goTo(&f, entry));
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/1 1, /2 2, */3 3, /4 4", try f.history());
    try testing.expectEqualStrings("/3", try asked(&f));
}
