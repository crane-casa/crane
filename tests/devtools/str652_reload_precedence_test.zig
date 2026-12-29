//! The user's own reload and address beside what a page asks for (GitHub #942,
//! #955, #961; [rulings str652-61, str652-63]): a reload and a navigation of a
//! page are one like the other, the last one asked for wins (tests/html/
//! str652_reload_order_test.zig), and what the browser's own side asks for stays
//! ahead of what the page does on its own. A client's reload does not wait for
//! the page that is on its way: Chrome's browser process starts it at once.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const Harness = @import("mcp1_harness.zig").Harness;
const events = @import("page_events.zig");
const Fixture = events.Fixture;
const markup = events.markup;

const pages = [_]events.Page{
    .{ "/a", markup("a", ""), events.asked_again },
    .{ "/b", markup("b", ""), events.asked_again },
    .{ "/c", markup("c", ""), events.asked_again },
    .{ "/two", markup("two", "<iframe src=/f1></iframe>"), events.asked_again },
    .{ "/pair", markup("pair", "<iframe src=/f1></iframe><iframe src=/g1></iframe>"), events.asked_again },
    .{ "/g1", "<!doctype html><title>g1</title>g1", events.asked_again },
    .{ "/f1", "<!doctype html><title>f1</title>f1", events.asked_again },
    .{ "/f2", "<!doctype html><title>f2</title>f2", events.asked_again },
    .{ "/said", "<!doctype html><title>" ++ events.Site.own_request ++ "</title>", events.asked_again },
};

fn start(f: *Fixture) !void {
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    errdefer f.stop();
    try f.enable();
    _ = try f.call("Network.enable", "{}");
}

/// The requests since the last call, without the cache's headers.
fn asked(f: *Fixture) ![]const u8 {
    const arena = f.arena_state.allocator();
    const all = try f.site.takeAsked(arena);
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (out.items.len > 0) try out.append(arena, ' ');
        try out.appendSlice(arena, line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len]);
    }
    return out.items;
}

test "an address that the user gives for a frame that reloads, while another frame's Back waits for its page: neither the reload nor the address waits for that (GitHub #1007)" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/pair");
    try f.run("frames[0].location.href = '/f2'");
    _ = try asked(&f);
    // The first frame's Back waits for its page.
    f.site.hold("/f1");
    _ = try f.evaluate("frames[0].history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    _ = try f.evaluate("frames[1].location.reload(), ''");
    try testing.expect(f.site.awaitAsked("/g1"));
    const before = f.rec.log.items.len;
    const answer = try f.rec.result(try addressForSecondFrame(&f));
    try testing.expect(answer.object.get("loaderId") != null);
    // The address's page is shown while the Back waits. (The answer does not say so:
    // it comes when the page is ready to be shown. A Back whose page comes in before
    // it is shown is over first: the next test. A host that was out of memory had it
    // so once; GitHub #1869.)
    try awaitShown(&f, before, "/c");
    try testing.expectEqualStrings("/f2 /c", try f.evaluate(shown));
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/f1 /c", try f.evaluate(shown));
    // The page that the first frame showed until then is one forward, beside the
    // address (docs/deviations.md, "apply the history step").
    try testing.expectEqualStrings("/pair pair, */pair pair, /pair pair", try f.history());
    try testing.expectEqualStrings("/f1 /g1 /c", try asked(&f));
}

test "an address that the user gives for a frame, whose page comes behind the one that another frame's Back waits for: the Back is over, and nothing is ahead of the address (GitHub #1869)" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/pair");
    try f.run("frames[0].location.href = '/f2'");
    _ = try asked(&f);
    f.site.hold("/f1");
    f.site.holdToo("/c");
    _ = try f.evaluate("frames[0].history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    const command = try addressForSecondFrame(&f);
    try testing.expect(f.site.awaitAsked("/c"));
    const before = f.rec.log.items.len;
    f.site.letGoOf("/f1");
    try awaitShown(&f, before, "/f1");
    try testing.expectEqualStrings("/f1 /g1", try f.evaluate(shown));
    f.site.letGo();
    try testing.expect((try f.rec.result(command)).object.get("loaderId") != null);
    try f.settle();
    try testing.expectEqualStrings("/f1 /c", try f.evaluate(shown));
    // HTML "clear the forward session history": the page that the first frame showed
    // before its Back was one forward, until the address took that place.
    try testing.expectEqualStrings("/pair pair, */pair pair", try f.history());
    try testing.expectEqualStrings("/f1 /c", try asked(&f));
}

/// What the two frames of /pair show.
const shown = "frames[0].location.pathname + ' ' + frames[1].location.pathname";

/// Page.navigate to /c for the second frame of the page, sent: its id.
fn addressForSecondFrame(f: *Fixture) !i64 {
    const tree = try f.call("Page.getFrameTree", "{}");
    const frame = cdp.at(tree, "frameTree.childFrames").?.array.items[1].object.get("frame").?.object.get("id").?.string;
    return f.rec.send("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/c\",\"frameId\":\"{s}\"}}", .{ f.origin, frame }), f.session);
}

/// Read until a frame is shown the page `path`, since the message `from`.
fn awaitShown(f: *Fixture, from: usize, path: []const u8) !void {
    const url = try std.fmt.allocPrint(f.arena_state.allocator(), "{s}{s}", .{ f.origin, path });
    _ = try f.rec.awaitEvent("Page.frameNavigated", f.session, from, &.{.{ .path = "params.frame.url", .equals = url }});
}

test "an address that the user gives while a frame's Back waits for its page: the Back goes with the page, as in Chrome" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/two");
    try f.run("frames[0].location.href = '/f2'");
    _ = try asked(&f);
    f.site.hold("/f1");
    _ = try f.evaluate("frames[0].history.back(), ''");
    try testing.expect(f.site.awaitHeld());
    const answer = try f.call("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/c\"}}", .{f.origin}));
    try testing.expect(answer.object.get("loaderId") != null);
    // It does not wait for the page that is held.
    try f.settle();
    try testing.expectEqualStrings("/two two, /two two, */c c", try f.history());
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("/two two, /two two, */c c", try f.history());
    try testing.expectEqualStrings("/f1 /c", try asked(&f));
}

test "an address that the user has given is not lost to a reload that the page asks for on its own" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/a");
    // A command would wait for the navigation; what the page asks for once it
    // has heard of the navigation does not. The fetch that says so is one that
    // the navigation leaves alone: it aborts the page's others in a task of its
    // own (navigate step 24.3), which comes before the timer or after it.
    _ = try f.evaluate("onbeforeunload = () => { setTimeout(() => { location.reload(); history.go(0); navigation.reload().committed.catch(() => {}); fetch('/asked', { keepalive: true }) }) }, ''");
    _ = try asked(&f);
    f.site.hold("/b");
    const command = try f.rec.send("Page.navigate", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"url\":\"{s}/b\"}}", .{f.origin}), f.session);
    try testing.expect(f.site.awaitHeld());
    try testing.expect(f.site.awaitAsked("/asked"));
    f.site.letGo();
    _ = try f.rec.result(command);
    try f.settle();
    try testing.expectEqualStrings("/a a, */b b", try f.history());
    const requests = try asked(&f);
    try testing.expect(std.mem.eql(u8, requests, "/b /asked") or std.mem.eql(u8, requests, "/asked /b"));
}

test "the user's reload ends the navigation that a page has on its way, and the client hears of one that was cancelled" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/a");
    _ = try asked(&f);
    try f.skip();
    f.site.hold("/b");
    _ = try f.evaluate("location.href = '/b', ''");
    try testing.expect(f.site.awaitHeld());
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    f.site.letGo();
    try f.settle();
    try testing.expectEqualStrings("*/a a", try f.history());
    try testing.expectEqualStrings("/b /a", try asked(&f));
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F1 /b
        \\frameStartedNavigating differentDocument F1 L2 /b
        \\frameStartedLoading F1
        \\loadingFailed Document net::ERR_ABORTED canceled
        \\frameStartedNavigating reload F1 L3 /a
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L3 /a
        \\frameStoppedLoading F1
    , .{ .methods = &.{ "frame", "loadingFailed Document" } });
}

test "a reload past the cache is one, though it ends a navigation that was on its way" {
    var f: Fixture = .{};
    try start(&f);
    defer f.stop();
    try f.navigate("/a");
    f.site.hold("/b");
    _ = try f.evaluate("location.href = '/b', ''");
    try testing.expect(f.site.awaitHeld());
    _ = try asked(&f);
    _ = try f.call("Page.reload", "{\"ignoreCache\":true}");
    try f.settle();
    const requests = try f.site.takeAsked(f.arena_state.allocator());
    try testing.expectEqualStrings("/a pragma: no-cache cache-control: no-cache\n", requests);
    // One right behind it that asks for nothing of the kind takes its place: the
    // page that is shown answers that one. (Each request has a connection of its
    // own, and the first one can be the last to come in; GitHub #1224.)
    try f.navigate("/said");
    try testing.expectEqualStrings("/said", try f.evaluate("document.title"));
    _ = try f.call("Page.reload", "{\"ignoreCache\":true}");
    try f.settle();
    try testing.expectEqualStrings("/said pragma: no-cache cache-control: no-cache", try f.evaluate("document.title"));
    _ = try f.rec.send("Page.reload", "{\"ignoreCache\":true}", f.session);
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    try testing.expectEqualStrings("/said cache-control: max-age=0", try f.evaluate("document.title"));
}

test "the MCP server loads a page again that is on its way to one that never answers (GitHub #961)" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    const site = try events.Site.start(testing.allocator, &pages);
    defer site.stop();
    var r = try h.tool("navigate_page", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"url\":\"http://127.0.0.1:{d}/a\"}}", .{site.listener.port()}));
    try testing.expect(!r.is_error);
    site.hold("/b");
    r = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => { document.title = 'before'; setTimeout(() => { location.href = '/b' }, 50) }\"}");
    try testing.expect(site.awaitHeld());
    r = try h.tool("navigate_page", "{\"pageId\":1,\"type\":\"reload\"}");
    try testing.expect(std.mem.indexOf(u8, r.text, "Successfully reloaded the page.") != null);
    r = try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => location.pathname + ' ' + document.title\"}");
    try testing.expectEqualStrings("Script ran on page and returned:\n```json\n\"/a a\"\n```", r.text);
}
