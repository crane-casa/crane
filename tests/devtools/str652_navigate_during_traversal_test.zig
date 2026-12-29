//! An address that the user or a tool gives while the tab goes back or forward
//! (GitHub #933).
//!
//! HTML's "navigate" ignores every navigation of a navigable that is
//! traversing (step 19). Chrome 160, Firefox 162 and, by its code, Safari let
//! the user's win: the traversal is given up, the history stays where it was,
//! and the address makes an entry after the one that is shown. So does Crane
//! ([ruling str652-61], docs/deviations.md). What a page asks for meanwhile is in
//! tests/html/str652_traversal_gives_way_test.zig; what a client hears of the
//! user's press on it is here (GitHub #975).
//!
//! The first list is Chrome for Testing 160.0.8195.19's, headless, from one raw
//! CDP session (wpt-results/lanes/str652/919-evidence/
//! chrome160-navigate-during-back.txt).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Fixture = events.Fixture;
const markup = events.markup;

const pages = [_]events.Page{
    .{ "/a", markup("a", ""), events.asked_again },
    .{ "/b", markup("b", "<a id=link href=/c>go on</a> <button id=again onclick=\"location.reload()\">again</button>"), events.asked_again },
    .{ "/c", markup("c", ""), events.asked_again },
    .{ "/framed", markup("framed", "<iframe src=/f1></iframe>"), events.asked_again },
    .{ "/f1", "<!doctype html><title>f1</title>f1", events.asked_again },
    .{ "/f2", "<!doctype html><title>f2</title>f2", events.asked_again },
    .{ "/f3", "<!doctype html><title>f3</title>f3", events.asked_again },
};

/// A tab with /a and /b behind each other, which asks the site for a page that
/// it goes back to.
fn start(f: *Fixture) !void {
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    errdefer f.stop();
    try f.enable();
    _ = try f.call("Network.enable", "{}");
    try f.navigate("/a");
    try f.navigate("/b");
    try f.skip();
}

fn send(f: *Fixture, comptime method: []const u8, comptime params: []const u8, args: anytype) !i64 {
    return f.rec.send(method, try std.fmt.allocPrint(f.arena_state.allocator(), params, args), f.session);
}

/// Page.navigate to `path`, and that its answer says that it has begun.
fn expectBegins(f: *Fixture, path: []const u8) !void {
    try expectBegan(f, try send(f, "Page.navigate", "{{\"url\":\"{s}{s}\"}}", .{ f.origin, path }));
}

fn expectBegan(f: *Fixture, command: i64) !void {
    const answer = f.rec.at(try f.rec.awaitResponse(command));
    if (cdp.stringAt(answer, "result.loaderId") != null and cdp.at(answer, "result.errorText") == null) return;
    std.debug.print("Page.navigate answers {f}\n", .{std.json.fmt(answer, .{})});
    return error.NavigationDidNotBegin;
}

test "an address that is given while Back waits for its page: the Back is told as cancelled, and the address's entry comes after the one that is shown, as in Chrome" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    f.site.hold("/a");
    _ = try f.evaluate("history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    try testing.expectEqualStrings("*/a a, /b b", try f.history());
    try expectBegins(&f, "/c");
    try f.settle();
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L3 /a
        \\frameStartedLoading F1
        \\loadingFailed Document net::ERR_ABORTED canceled
        \\frameStartedNavigating differentDocument F1 L4 /c
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L4 /c
        \\frameStoppedLoading F1
    , .{ .methods = &.{ "frame", "loadingFailed Document" } });
    try testing.expectEqualStrings("/a a, /b b, */c c", try f.history());
    // The Back's page comes late, and changes nothing.
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/a a, /b b, */c c", try f.history());
    try testing.expectEqualStrings("c", try f.evaluate("document.title"));
    // Back is as it was: to the page that the address was given at.
    try f.run("history.back()");
    try testing.expectEqualStrings("/a a, */b b, /c c", try f.history());
}

test "an address that comes right behind the Back, before the traversal has begun: a page's Back, and the browser's own" {
    for ([_]bool{ true, false }) |by_page| {
        var f: Fixture = .{};
        try start(&f);
        defer f.stop();
        const entries = try f.call("Page.getNavigationHistory", "{}");
        const first = entries.object.get("entries").?.array.items[0].object.get("id").?.integer;
        // The Back's page does not come before the address has been given, however
        // late the host gets to that: it is let go once the address's is there.
        f.site.hold("/a");
        // Both are sent before either is answered.
        const back = if (by_page) try send(&f, "Runtime.evaluate", "{{\"expression\":\"history.back()\"}}", .{}) else try send(&f, "Page.navigateToHistoryEntry", "{{\"entryId\":{d}}}", .{first});
        const address = try send(&f, "Page.navigate", "{{\"url\":\"{s}/c\"}}", .{f.origin});
        _ = try f.rec.result(back);
        try expectBegan(&f, address);
        try f.settle();
        try testing.expectEqualStrings("/a a, /b b, */c c", try f.history());
        f.site.letGo();
        try f.settle();
        try testing.expectEqualStrings("/a a, /b b, */c c", try f.history());
    }
}

test "an address that comes as the Back's page does: the tab is at the address, whichever is first" {
    for (0..8) |_| {
        var f: Fixture = .{};
        try start(&f);
        defer f.stop();
        f.site.hold("/a");
        _ = try f.evaluate("history.back(), ''");
        try testing.expect(f.site.awaitHeld());
        f.site.letGo();
        try expectBegins(&f, "/c");
        try f.settle();
        const history = try f.history();
        // Shown before the address came, the Back's page is the entry before it.
        const either = std.mem.eql(u8, history, "/a a, /b b, */c c") or std.mem.eql(u8, history, "/a a, */c c");
        if (!either) std.debug.print("{s}\n", .{history});
        try testing.expect(either);
    }
}

test "an address inside the page that is shown, given while Back waits for its page" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    f.site.hold("/a");
    _ = try f.evaluate("history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    const answer = try f.call("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/b#x\"}}", .{f.origin}));
    // No loader of its own, and no error: it is in the document.
    try testing.expect(cdp.at(answer, "loaderId") == null and cdp.at(answer, "errorText") == null);
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/a a, /b b, */b#x b", try f.history());
}

test "an address for a frame, given while the frame goes back" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/framed");
    try f.run("frames[0].location.href = '/f2'");
    const tree = try f.call("Page.getFrameTree", "{}");
    const frame = cdp.at(tree, "frameTree.childFrames").?.array.items[0].object.get("frame").?.object.get("id").?.string;
    f.site.hold("/f1");
    _ = try f.evaluate("history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    try expectBegan(&f, try send(&f, "Page.navigate", "{{\"url\":\"{s}/f3\",\"frameId\":\"{s}\"}}", .{ f.origin, frame }));
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/f3 5", try f.evaluate("frames[0].location.pathname + ' ' + history.length"));
    // The step before it is the frame's page that was shown.
    try f.run("history.back()");
    try testing.expectEqualStrings("/f2", try f.evaluate("frames[0].location.pathname"));
}

/// The middle of `#id`, as Input.dispatchMouseEvent takes it.
fn middleOf(f: *Fixture, id: []const u8) ![]const u8 {
    return f.evaluate(try std.fmt.allocPrint(f.arena_state.allocator(), "(r => (r.x + r.width / 2) + ',\"y\":' + (r.y + r.height / 2))(document.getElementById('{s}').getBoundingClientRect())", .{id}));
}

test "a mouse press on a link, and on a button that reloads, while Back waits for its page: the client hears that the Back is cancelled, as in Chrome" {
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{
            "link",
            \\frameStartedNavigating historyDifferentDocument F1 L3 /a
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating differentDocument F1 L4 /c
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L4 /c
            \\frameStoppedLoading F1
            ,
            "/a a, /b b, */c c",
        },
        .{
            "again",
            \\frameStartedNavigating historyDifferentDocument F1 L3 /a
            \\frameStartedLoading F1
            \\loadingFailed Document net::ERR_ABORTED canceled
            \\frameStartedNavigating reload F1 L4 /b
            \\frameStartedLoading F1
            \\frameNavigated Navigation F1 L4 /b
            \\frameStoppedLoading F1
            ,
            "/a a, */b b",
        },
    }) |case| {
        const id, const hears, const history = case;
        var f: Fixture = .{};
        try start(&f);
        defer f.stop();
        errdefer std.debug.print("{s}\n", .{id});
        // Before the Back, for what the page answers waits then.
        const at = try middleOf(&f, id);
        f.site.hold("/a");
        _ = try f.evaluate("history.back(), ''");
        try testing.expect(f.site.awaitHeld());
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| {
            _ = try f.rec.result(try send(&f, "Input.dispatchMouseEvent", "{{\"type\":\"{s}\",\"x\":{s},\"button\":\"left\",\"clickCount\":1}}", .{ kind, at }));
        }
        try f.settle();
        try f.expectHeard(hears, .{ .methods = &.{ "frameStarted", "frameNavigated", "frameStopped", "loadingFailed Document" } });
        try testing.expectEqualStrings(history, try f.history());
        f.site.letGo();
        try f.settle();
        try testing.expectEqualStrings(history, try f.history());
    }
}
