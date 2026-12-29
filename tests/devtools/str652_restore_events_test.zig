//! What a page session hears when the back/forward cache shows a page again,
//! and when a traversal has to load one, beside what Chrome's session hears
//! (GitHub #567, #449, #884).
//!
//! The lists are Chrome for Testing 160.0.8195.19's, headless, with its
//! back/forward cache on, from one raw CDP session over the pages below
//! (wpt-results/lanes/str652/old3-evidence/chrome160-{restore,domains,late,
//! kinds,state,crash}.txt and old4-evidence/chrome160-inframe.txt). A line that begins
//! with "+" is Crane's alone:
//! - the page that is left says its pagehide, for it is the same renderer:
//!   Chrome's session has gone over to the other page's by then;
//! - once Chrome's list is through, what Chrome leaves out ([ruling
//!   str652-55]; docs/deviations.md): the frames that came back with the page,
//!   each with its contexts, and how far each document has come. Playwright
//!   and Puppeteer forget the page's frames at the main frame's frameNavigated,
//!   and Playwright's goBack() waits for a "load" that comes after it: over a
//!   connection to Chrome 160 it waits until its timeout.
//! The answers of the commands are left out of the comparison (Chrome's
//! browser process tells of a navigation before its renderer has answered the
//! script that asked for it), and so are the paints and the network's quiet,
//! which come when they come.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const events = @import("page_events.zig");
const Fixture = events.Fixture;
const Page = events.Page;
const markup = events.markup;
const memory_limit = events.memory_limit;

const pages = [_]Page{
    .{ "/a", markup("a", ""), "" },
    .{ "/b", markup("b", ""), "" },
    .{ "/c", markup("c", ""), "" },
    .{ "/framed", markup("framed", "<iframe src=/f1></iframe>"), "" },
    .{ "/nested", "<!doctype html><title>nested</title><iframe name=one src=/framed></iframe>", "" },
    .{ "/f1", "<!doctype html><title>f1</title>f1", "" },
    .{ "/f2", "<!doctype html><title>f2</title>f2", "" },
    .{ "/f3", "<!doctype html><title>f3</title>f3", "" },
    .{ "/form", "<!doctype html><title>form</title><form method=post action=/posted><input name=p value=1></form>", "" },
    .{ "/posted", "<!doctype html><title>posted</title>posted", "" },
    .{ "/styled", "<!doctype html><title>styled</title><style id=s>p { color: red }</style><p>styled", "" },
    .{ "/work", "<!doctype html><title>work</title><script>function work(n) {\n  return n;\n}</script>", "" },
};

// ============================================================================
// Chrome's lists
// ============================================================================

test "a page that the back/forward cache shows again: the start of the traversal, the page's contexts and console as they were, its pageshow, and its frameNavigated with its own loader id, as Chrome tells them" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.expectHeard(
        \\frameStartedNavigating differentDocument F1 L1 /a
        \\frameStartedLoading F1
        \\lifecycle init L1 F1
        \\executionContextsCleared
        \\frameNavigated Navigation F1 L1 /a
        \\contextCreated C1 F1
        \\console a runs
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L1 F1
        \\loadEventFired
        \\lifecycle load L1 F1
        \\console a pageshow false
        \\frameStoppedLoading F1
    , .{});
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L3 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{});
    try f.run("history.forward()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L4 /b
        \\frameStartedLoading F1
        \\+ console a pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C2 F1
        \\console b runs
        \\console b pageshow false
        \\console b pagehide true
        \\console b pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L2 /b
        \\+ lifecycle DOMContentLoaded L2 F1
        \\+ lifecycle load L2 F1
    , .{});
    try f.goToEntry(-1);
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L5 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\console a pagehide true
        \\console a pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{});
    // The contexts and the scripts' values are the page's own.
    try testing.expectEqualStrings("a", try f.evaluate("document.title"));
}

test "the frames of a page that is shown again are told after it, each before its contexts, and a click in one finds it" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/nested");
    try f.skip();
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L7 /nested
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console framed runs
        \\console framed pageshow false
        \\console framed pagehide true
        \\console framed pageshow true
        \\frameNavigated BackForwardCacheRestore F1 L1 /nested
        \\+ frameAttached F2
        \\+ frameNavigated BackForwardCacheRestore F2 L3 /framed
        \\+ contextCreated C2 F2
        \\+ frameAttached F3
        \\+ frameNavigated BackForwardCacheRestore F3 L5 /f1
        \\+ contextCreated C3 F3
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
        \\+ lifecycle DOMContentLoaded L3 F2
        \\+ lifecycle load L3 F2
        \\+ lifecycle DOMContentLoaded L5 F3
        \\+ lifecycle load L5 F3
    , .{});
    // The context that was told is the frame's: its id is good.
    const from = f.rec.log.items.len;
    _ = try f.call("Runtime.disable", "{}");
    _ = try f.call("Runtime.enable", "{}");
    var found = false;
    // By index: each command adds to the log, which may move as it grows.
    for (from..f.rec.log.items.len) |i| {
        const message = f.rec.at(i);
        if (!std.mem.eql(u8, cdp.stringAt(message, "method") orelse "", "Runtime.executionContextCreated")) continue;
        const context = cdp.at(message, "params.context").?;
        const arena = f.arena_state.allocator();
        const answer = try f.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":\"location.pathname\",\"contextId\":{d}}}", .{context.object.get("id").?.integer}));
        if (std.mem.eql(u8, cdp.stringAt(answer, "result.value").?, "/f1")) found = true;
    }
    try testing.expect(found);
}

test "every domain that has something to say of a page says it again when the page is shown again: its worlds, its scripts, its log entries, its style sheets and its document" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    for ([_][]const u8{ "DOM.enable", "Log.enable", "Debugger.enable", "CSS.enable" }) |method| _ = try f.call(method, "{}");
    _ = try f.call("Page.addScriptToEvaluateOnNewDocument", "{\"source\":\"\",\"worldName\":\"w\"}");
    try f.navigate("/a");
    _ = try f.evaluate("fetch('/nothing'), ''");
    _ = try f.rec.awaitEvent("Log.entryAdded", f.session, f.told, &.{});
    try f.navigate("/styled");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.go(-2)");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L4 /a
        \\frameStartedLoading F1
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\log entry network Failed to load resource: the server responded with a status of 404 (Not Found)
        \\documentUpdated
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
    , .{ .methods = &.{ "frame", "executionContextsCleared", "log entry", "documentUpdated", "lifecycle", "styleSheetAdded" } });
    try f.run("history.forward()");
    const said = try f.heard(.{ .methods = &.{ "executionContextsCleared", "contextCreated", "scriptParsed", "styleSheetAdded", "documentUpdated", "frameNavigated" } });
    // Both worlds' contexts, in either order; the sheet and the document
    // before the page is said to be there.
    try testing.expect(std.mem.indexOf(u8, said, "other world") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "contextCreated"));
    const sheet = std.mem.indexOf(u8, said, "styleSheetAdded") orelse return error.NoStyleSheet;
    const updated = std.mem.indexOf(u8, said, "documentUpdated") orelse return error.NoDocumentUpdated;
    const navigated = std.mem.indexOf(u8, said, "frameNavigated BackForwardCacheRestore F1 L2 /styled") orelse return error.NotNavigated;
    try testing.expect(sheet < updated and updated < navigated);
    // And back at /a its scripts: the page's own.
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.indexOf(u8, try f.heard(.{ .methods = &.{"scriptParsed"} }), "scriptParsed /a") != null);
}

test "a breakpoint that a client set by its script's URL holds in each page of the tab that has the script: loaded, reloaded, and shown again" {
    // DevTools' logpoint: its condition speaks, and lets the script go on. Of
    // two sessions, as DevTools' MCP server has them: one with Debugger alone.
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    const arena = f.arena_state.allocator();
    try f.enable();
    const other = try f.attach();
    for ([_][]const u8{ f.session, other }, [_][]const u8{ "first", "other" }) |session, who| {
        _ = try f.rec.result(try f.rec.send("Debugger.enable", "{}", session));
        _ = try f.rec.result(try f.rec.send("Debugger.setBreakpointByUrl", try std.fmt.allocPrint(arena, "{{\"lineNumber\":1,\"url\":\"{s}/work\",\"condition\":\"console.log('{s}', n), false\"}}", .{ f.origin, who }), session));
    }
    const logged: Fixture.Only = .{ .methods = &.{"console "} };
    try f.navigate("/work");
    try f.skip();
    _ = try f.evaluate("work(1)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.run("location.reload()");
    _ = try f.evaluate("work(2)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.navigate("/b");
    try f.navigate("/work");
    try f.skip();
    _ = try f.evaluate("work(3)");
    try f.expectHeard("console first\nconsole other", logged);
    try f.goToEntry(-2);
    try f.skip();
    _ = try f.evaluate("work(4)");
    try f.expectHeard("console first\nconsole other", logged);
}

test "a navigation that the restored page's pageshow starts is told before the restore's end, as in Chrome" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    _ = try f.evaluate("addEventListener('pageshow', () => { location.href = '/c'; }), ''");
    try f.navigate("/b");
    try f.skip();
    _ = try f.evaluate("history.back()");
    _ = try f.rec.awaitEvent("Page.loadEventFired", f.session, f.told, &.{});
    try f.settle();
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L3 /a
        \\frameStartedLoading F1
        \\+ console b pagehide true
        \\frameStoppedLoading F1
        \\executionContextsCleared
        \\contextCreated C1 F1
        \\console a runs
        \\console a pageshow false
        \\console a pagehide true
        \\console a pageshow true
        \\frameRequestedNavigation scriptInitiated F1 /c
        \\frameStartedNavigating differentDocument F1 L4 /c
        \\frameStartedLoading F1
        \\frameNavigated BackForwardCacheRestore F1 L1 /a
        \\+ lifecycle DOMContentLoaded L1 F1
        \\+ lifecycle load L1 F1
        \\+ console a pagehide true
        \\lifecycle init L4 F1
        \\executionContextsCleared
        \\frameNavigated Navigation F1 L4 /c
        \\contextCreated C3 F1
        \\console c runs
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L4 F1
        \\loadEventFired
        \\lifecycle load L4 F1
        \\console c pageshow false
        \\frameStoppedLoading F1
    , .{});
}

test "each session of a tab hears a restore for itself, with the domains it enabled; one that comes later finds the page's frames, contexts and console" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const quiet = try f.attach();
    _ = try f.rec.result(try f.rec.send("Page.enable", "{}", quiet));
    try f.navigate("/framed");
    try f.navigate("/b");
    try f.skip();
    const from = f.told;
    try f.run("history.back()");
    f.told = from;
    // Page alone: no context, no console, no lifecycle.
    try testing.expectEqualStrings(
        \\frameStartedNavigating historyDifferentDocument F1 L5 /framed
        \\frameStartedLoading F1
        \\frameStoppedLoading F1
        \\frameNavigated BackForwardCacheRestore F1 L1 /framed
        \\frameAttached F2
        \\frameNavigated BackForwardCacheRestore F2 L3 /f1
    , try f.heard(.{ .session = quiet }));
    // Nobody hears the page left and shown again.
    for ([_][]const u8{ quiet, f.session }) |session| {
        _ = try f.rec.result(try f.rec.send("Target.detachFromTarget", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"sessionId\":\"{s}\"}}", .{session}), ""));
    }
    const host = try f.browserHost();
    try testing.expect(try host.traverseHistoryAndWait(f.tab, 1, .{ .wait = .complete }));
    try testing.expect(try host.traverseHistoryAndWait(f.tab, -1, .{ .wait = .complete }));
    f.session = try f.attach();
    try f.settle();
    _ = try f.call("Page.enable", "{}");
    _ = try f.call("Page.getFrameTree", "{}");
    try f.skip();
    _ = try f.call("Runtime.enable", "{}");
    const said = try f.heard(.{});
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "contextCreated"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, said, "console framed runs"));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, said, "console framed pageshow true"));
}

test "a promise that a page left for the back/forward cache still owes is answered at once, as Chrome answers a session whose page has gone" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    const waiting = try f.rec.send("Runtime.evaluate", "{\"expression\":\"new Promise(done => { settle = done; })\",\"awaitPromise\":true}", f.session);
    try f.navigate("/b");
    const answer = f.rec.at(try f.rec.awaitResponse(waiting));
    try testing.expectEqualStrings("Inspected target navigated or closed", cdp.stringAt(answer, "error.message") orelse "no error");
    try f.run("history.back()");
    // Its page may settle it now: nobody hears it a second time.
    _ = try f.evaluate("settle(1), ''");
    try f.settle();
    var answers: usize = 0;
    for (f.rec.log.items) |message| {
        const id = cdp.at(message.value, "id") orelse continue;
        answers += @intFromBool(id == .integer and id.integer == waiting);
    }
    try testing.expectEqual(@as(usize, 1), answers);
}

test "how a navigation began and what kind it is: a reload, a traversal that loads, in the page and in its frame" {
    var f: Fixture = .{};
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    defer f.stop();
    try f.enable();
    const only: Fixture.Only = .{ .methods = &.{ "frameRequestedNavigation", "frameStartedNavigating" } };
    try f.navigate("/a");
    try f.navigate("/framed");
    try f.skip();
    try f.run("location.reload()");
    try f.expectHeard(
        \\frameRequestedNavigation reload F1 /framed
        \\frameStartedNavigating reload F1 L5 /framed
        \\frameRequestedNavigation initialFrameNavigation F3 /f1
        \\frameStartedNavigating differentDocument F3 L7 /f1
    , only);
    try f.run("history.go(0)");
    try f.expectHeard(
        \\frameRequestedNavigation reload F1 /framed
        \\frameStartedNavigating reload F1 L8 /framed
        \\frameRequestedNavigation initialFrameNavigation F4 /f1
        \\frameStartedNavigating differentDocument F4 L10 /f1
    , only);
    _ = try f.call("Page.reload", "{}");
    try f.settle();
    try f.expectHeard(
        \\frameStartedNavigating reload F1 L11 /framed
        \\frameRequestedNavigation initialFrameNavigation F5 /f1
        \\frameStartedNavigating differentDocument F5 L13 /f1
    , only);
    try f.run("frames[0].location = '/f2'");
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F5 /f2
        \\frameStartedNavigating differentDocument F5 L14 /f2
    , only);
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F5 L15 /f1
    , only);
    try f.run("frames[0].location.reload()");
    try f.expectHeard(
        \\frameRequestedNavigation reload F5 /f1
        \\frameStartedNavigating reload F5 L16 /f1
    , only);
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L17 /a
    , only);
    // The frame of a page that a traversal loads goes where the step has it.
    try f.goToEntry(1);
    try f.expectHeard(
        \\frameStartedNavigating historyDifferentDocument F1 L18 /framed
        \\frameRequestedNavigation initialFrameNavigation F6 /f1
        \\frameStartedNavigating historyDifferentDocument F6 L20 /f1
    , only);
}

// ============================================================================
// Page.backForwardCacheNotUsed
// ============================================================================

const not_used: Fixture.Only = .{ .methods = &.{ "frameNavigated Navigation F1", "backForwardCacheNotUsed", "contextCreated" } };

test "the fixture waits for what a page starts, however long its server takes" {
    var f: Fixture = .{};
    try f.start(.{ .back_forward_cache_size = 0 }, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.navigate("/form");
    for ([_]struct { []const u8, []const u8, u32 }{
        .{ "history.back()", "a", 1000 },
        .{ "history.forward()", "form", 200 },
        .{ "document.forms[0].submit(), ''", "posted", 200 },
        .{ "location.href = '/framed', ''", "framed /f1", 200 },
        .{ "title = 'left', location.reload()", "framed /f1", 200 },
        .{ "frames[0].location = '/f2', ''", "framed /f2", 200 },
        .{ "history.back()", "framed /f1", 200 },
        .{ "document.body.append(Object.assign(document.createElement('a'), { id: 'link', href: '/b' })), link.click()", "b", 200 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        f.site.takes_ms.store(case[2], .release);
        try f.run(case[0]);
        try testing.expectEqualStrings(case[1], try f.evaluate("[window.title || document.title, ...[...document.querySelectorAll('iframe')].map(f => f.contentWindow.location.pathname)].join(' ')"));
    }
}

test "a traversal that has to load its page says why the back/forward cache had none, once the page is there" {
    // Chrome adds BrowsingInstanceNotSwapped to a page that could not be kept
    // and was left for one of its own site: its processes' own reason, which
    // no page of Crane has.
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/form");
    try f.run("document.forms[0].submit(), ''");
    try f.navigate("/b");
    try f.skip();
    // Made of a POST.
    try f.run("history.back()");
    try f.expectHeard(
        \\frameNavigated Navigation F1 L4 /posted
        \\backForwardCacheNotUsed F1 L4 Circumstantial HTTPMethodNotGET tree /posted HTTPMethodNotGET
        \\contextCreated C4 F1
    , not_used);
    // A lock that its frame holds, which the next page asks for.
    try f.navigate("/framed");
    _ = try f.evaluate("frames[0].navigator.locks.request('l', () => new Promise(() => {})), ''");
    try f.settle();
    try f.navigate("/b");
    try f.run("navigator.locks.request('l', () => {}), ''");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " PageSupportNeeded WebLocksContention tree /framed [ /f1 WebLocksContention ]"));
    // A message for a BroadcastChannel of its frame's.
    try f.navigate("/framed");
    _ = try f.evaluate("window.channel = new frames[0].BroadcastChannel('b'), channel.onmessage = () => {}, ''");
    try f.navigate("/b");
    try f.run("new BroadcastChannel('b').postMessage(1), ''");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial BroadcastChannelOnMessage tree /framed [ /f1 BroadcastChannelOnMessage ]"));
    // A page with no HTTP address.
    try f.navigate("data:text/html,<title>data</title>");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial SchemeNotHTTPOrHTTPS tree data:text/html,<title>data</title> SchemeNotHTTPOrHTTPS"));
    // A page whose popup could still reach it.
    try f.navigate("/a");
    _ = try f.call("Runtime.evaluate", "{\"expression\":\"open('/c'), ''\",\"userGesture\":true}");
    try f.navigate("/b");
    try f.skip();
    try f.run("history.back()");
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial RelatedActiveContentsExist tree /a RelatedActiveContentsExist"));
    // A page that is there again from the cache, a reload and a new page say
    // nothing.
    try f.navigate("/f1");
    try f.run("location.reload()");
    try testing.expectEqualStrings("", try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }));
}

test "a page that made room for another in the back/forward cache, and a Browser with no such cache, say so" {
    {
        var f: Fixture = .{};
        try f.start(.{ .back_forward_cache_size = 1 }, &pages);
        defer f.stop();
        try f.enable();
        for ([_][]const u8{ "/a", "/b", "/c" }) |path| try f.navigate(path);
        try f.skip();
        try f.run("history.go(-2)");
        try f.expectHeard("frameNavigated Navigation F1 L4 /a\nbackForwardCacheNotUsed F1 L4 Circumstantial CacheLimit tree /a CacheLimit\ncontextCreated C4 F1", not_used);
        // What the page itself is told is that there was a reason.
        try testing.expectEqualStrings("masked", try f.evaluate("performance.getEntriesByType('navigation')[0].notRestoredReasons.reasons.map(r => r.reason).join()"));
    }
    {
        var f: Fixture = .{};
        try f.start(.{ .back_forward_cache_size = 0 }, &pages);
        defer f.stop();
        try f.enable();
        for ([_][]const u8{ "/a", "/b" }) |path| try f.navigate(path);
        try f.skip();
        try f.run("history.back()");
        try f.expectHeard("frameNavigated Navigation F1 L3 /a\nbackForwardCacheNotUsed F1 L3 Circumstantial BackForwardCacheDisabled tree /a BackForwardCacheDisabled\ncontextCreated C3 F1", not_used);
    }
}

test "the pages that a renderer's crash took say so when Back loads them again" {
    var f: Fixture = .{};
    try f.start(.{ .js_memory_limit = memory_limit }, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.navigate("/b");
    const from = f.rec.log.items.len;
    _ = try f.rec.send("Runtime.evaluate", "{\"expression\":\"function step() { const next = Promise.resolve().then(step); next.held = new Array(8192).fill(0); return next; } step(); 1; new Promise(() => {})\",\"awaitPromise\":true}", f.session);
    _ = try f.rec.awaitEvent("Inspector.targetCrashed", f.session, from, &.{});
    // The tab is in another Browser from here on, which the fixture cannot look into.
    const crashed = f.rec.log.items.len;
    _ = try f.call("Page.reload", "{}");
    _ = try f.rec.awaitEvent("Page.loadEventFired", f.session, crashed, &.{});
    try f.skip();
    _ = try f.evaluate("history.back()");
    _ = try f.rec.awaitEvent("Page.backForwardCacheNotUsed", f.session, f.told, &.{});
    try testing.expect(std.mem.endsWith(u8, try f.heard(.{ .methods = &.{"backForwardCacheNotUsed"} }), " Circumstantial RendererProcessCrashed tree /a RendererProcessCrashed"));
}

// ============================================================================
// Page.getNavigationHistory's titles
// ============================================================================

test "an entry has the title its document had while it was the current one; the one a restore shows has the restored document's" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try f.run("document.title = 'a2'; history.pushState(1, '', '/a?1'); document.title = 'a3'");
    try testing.expectEqualStrings("/a a2, */a?1 a3", try f.history());
    try f.navigate("/b");
    // Chrome loads /a here, for a kept page comes back at the entry it was
    // left at alone; Crane shows it again, with the title it has.
    try f.run("history.go(-2)");
    try testing.expectEqualStrings("*/a a3, /a?1 a3, /b b", try f.history());
    try f.run("document.title = 'a4'");
    try testing.expectEqualStrings("*/a a4, /a?1 a3, /b b", try f.history());
    try f.run("history.forward()");
    try testing.expectEqualStrings("/a a4, */a?1 a3, /b b", try f.history());
}
