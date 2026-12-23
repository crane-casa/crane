//! What a page session hears of a frame that navigates or goes, of a
//! navigation inside a document, of who asked for a navigation, and of a
//! reload that ignores the cache, beside what Chrome's session hears (GitHub
//! #885).
//!
//! The lists are Chrome for Testing 160.0.8195.19's, headless, from one raw
//! CDP session over the pages below (wpt-results/lanes/str652/
//! {old3,885}-evidence/chrome160-{kinds,gone,reasons,intercept,early,
//! reloads}.txt, made by the probe beside them). Left out of them: the
//! deprecated frameScheduledNavigation pair and the experimental
//! frameSubtreeWillBeDetached, the paints and the network's quiet, and the
//! second frameStartedLoading that Chrome sends of a navigation that the
//! navigation API intercepted. A line that begins with "+" is Crane's alone:
//! a page that is left says its pagehide, for it is the same renderer.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Fixture = events.Fixture;
const markup = events.markup;

const cached = "Cache-Control: max-age=1000\r\nETag: \"1\"\r\n";

const pages = [_]events.Page{
    .{ "/a", markup("a", ""), "" },
    .{ "/b", markup("b", ""), "" },
    .{ "/framed", markup("framed", "<iframe src=/f1></iframe>"), "" },
    .{ "/nested", "<!doctype html><title>nested</title><iframe src=/holder></iframe>", "" },
    .{ "/blank", "<!doctype html><title>blank</title><iframe></iframe>", "" },
    .{ "/holder", "<!doctype html><title>holder</title><iframe src=/f1></iframe>", "" },
    .{ "/f1", "<!doctype html><title>f1</title>f1", "" },
    .{ "/f2", "<!doctype html><title>f2</title>f2", "" },
    .{ "/f3", "<!doctype html><title>f3</title>f3", "" },
    .{ "/links", "<!doctype html><title>links</title><a id=a href=/a>a</a><a id=h href=#x>h</a><a id=b href=/b target=_self>b</a>" ++
        "<form id=g action=/a><input name=q></form><form id=p action=/a method=post><input name=p value=1></form>" ++
        "<svg><a id=s href=/a><text>s</text></a></svg><map><area id=r href=/a></map>" ++
        "<iframe name=in src=/f1></iframe><a id=i href=/f2 target=in>i</a>", "" },
    .{ "/meta", "<!doctype html><title>meta</title><meta http-equiv=refresh content='0;url=/a'>", "" },
    .{ "/header", "<!doctype html><title>header</title>", "Refresh: 0;url=/a\r\n" },
    .{ "/again", "<!doctype html><title>again</title><script>if (!sessionStorage.n) { sessionStorage.n = 1; const m = document.createElement('meta'); m.httpEquiv = 'refresh'; m.content = '0'; document.head.append(m); }</script>", "" },
    .{ "/api", "<!doctype html><title>api</title><script>navigation.addEventListener('navigate', e => { if (e.canIntercept) e.intercept({ handler: () => new Promise(done => setTimeout(done, 20)) }); })</script>", "" },
    .{ "/late", "<!doctype html><title>late</title><script>history.pushState(1, '', '/late?1'); location.hash = 'x'; addEventListener('load', () => { history.replaceState(2, '', '/late?2'); })</script>", "" },
    .{ "/cached", "<!doctype html><title>cached</title><script>console.log('cached runs')</script><script src=/s.js></script><iframe src=/framed.html></iframe>", cached },
    .{ "/framed.html", "<!doctype html><title>frame</title>", cached },
    .{ "/s.js", "1", cached },
};

/// Another numbering of what comes: the first loader that the next events name
/// is L1 - an initial about:blank's too.
fn afresh(f: *Fixture) !void {
    try f.skip();
    f.names.clearRetainingCapacity();
}

/// The ids of the execution contexts that there are now of the page's frames,
/// in the order they were made: not the page's own.
fn frameContexts(f: *Fixture) ![]const i64 {
    const arena = f.arena_state.allocator();
    var ids: std.ArrayList(i64) = .empty;
    for (f.rec.log.items) |message| {
        const method = cdp.stringAt(message.value, "method") orelse continue;
        if (std.mem.eql(u8, method, "Runtime.executionContextsCleared")) ids.clearRetainingCapacity();
        if (std.mem.eql(u8, method, "Runtime.executionContextDestroyed")) {
            const id = cdp.at(message.value, "params.executionContextId").?.integer;
            if (std.mem.indexOfScalar(i64, ids.items, id)) |i| _ = ids.orderedRemove(i);
        }
        if (!std.mem.eql(u8, method, "Runtime.executionContextCreated")) continue;
        if (std.mem.eql(u8, cdp.stringAt(message.value, "params.context.auxData.frameId").?, f.target)) continue;
        try ids.append(arena, cdp.at(message.value, "params.context.id").?.integer);
    }
    return ids.items;
}

/// A command for each of `contexts` that waits for a promise that nothing
/// settles: their ids.
fn waitIn(f: *Fixture, contexts: []const i64) ![]const i64 {
    const arena = f.arena_state.allocator();
    const commands = try arena.alloc(i64, contexts.len);
    for (contexts, commands) |context, *command| command.* = try f.rec.send("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":\"new Promise(() => {{}})\",\"contextId\":{d},\"awaitPromise\":true}}", .{context}), f.session);
    // One that is answered after them: they are waiting.
    _ = try f.evaluate("1");
    return commands;
}

/// Each of `commands` is refused with `message`, before the event `before`.
fn expectRefused(f: *Fixture, commands: []const i64, message: []const u8, before: []const u8, from: usize) !void {
    for (commands) |command| {
        const at = try f.rec.awaitResponse(command);
        try testing.expectEqualStrings(message, cdp.stringAt(f.rec.at(at), "error.message") orelse return error.Answered);
        try testing.expect(at < f.rec.eventIndex(before, f.session, from, &.{}).?);
    }
}

fn frameId(f: *Fixture) ![]const u8 {
    const tree = try f.call("Page.getFrameTree", "{}");
    return f.arena_state.allocator().dupe(u8, cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?);
}

test "a frame that goes to another document: its execution contexts go first, each with the answer of the command that waits in it, and its isolated world is made for the next document" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/framed");
    const arena = f.arena_state.allocator();
    _ = try f.call("Page.createIsolatedWorld", try std.fmt.allocPrint(arena, "{{\"frameId\":\"{s}\",\"worldName\":\"w\"}}", .{try frameId(&f)}));
    const contexts = try frameContexts(&f);
    try testing.expectEqual(2, contexts.len);
    const waiting = try waitIn(&f, contexts);
    const from = f.rec.log.items.len;
    try afresh(&f);
    try f.run("frames[0].location = '/f2', ''");
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F1 /f2
        \\frameStartedNavigating differentDocument F1 L1 /f2
        \\frameStartedLoading F1
        \\contextDestroyed C1
        \\contextDestroyed C2
        \\lifecycle init L1 F1
        \\frameNavigated Navigation F1 L1 /f2
        \\contextCreated C3 F1
        \\contextCreated C4 F1 other world
        \\lifecycle DOMContentLoaded L1 F1
        \\lifecycle load L1 F1
        \\frameStoppedLoading F1
    , .{});
    try expectRefused(&f, waiting, "Execution context was destroyed.", "Page.frameNavigated", from);
    // The contexts that were made are the frame's, one in each world.
    const made = try frameContexts(&f);
    try testing.expectEqual(2, made.len);
    _ = try f.evaluate("frames[0].seen = 'page', ''");
    for (made, [_][]const u8{ "/f2 page", "/f2 undefined" }) |context, expected| {
        const answer = try f.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":\"location.pathname + ' ' + self.seen\",\"contextId\":{d}}}", .{context}));
        try testing.expectEqualStrings(expected, cdp.stringAt(answer, "result.value").?);
    }
}

test "a frame that is gone is told so, and then its execution contexts: one that is removed, those inside it before it, and those of the document that a frame leaves" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/nested");
    var waiting = try waitIn(&f, try frameContexts(&f));
    try testing.expectEqual(2, waiting.len);
    try afresh(&f);
    var from = f.rec.log.items.len;
    // The page holds the frame's Window: its realm lives on.
    try f.run("window.kept = frames[0]; document.querySelector('iframe').remove(), ''");
    try f.expectHeard(
        \\frameDetached F1
        \\contextDestroyed C1
        \\frameDetached F2
        \\contextDestroyed C2
    , .{});
    for (waiting) |command| try testing.expectEqualStrings("Execution context was destroyed.", cdp.stringAt(f.rec.at(try f.rec.awaitResponse(command)), "error.message").?);
    try f.navigate("/nested");
    waiting = try waitIn(&f, try frameContexts(&f));
    try afresh(&f);
    from = f.rec.log.items.len;
    try f.run("frames[0].location = '/f2', ''");
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F1 /f2
        \\frameStartedNavigating differentDocument F1 L1 /f2
        \\frameStartedLoading F1
        \\frameDetached F2
        \\contextDestroyed C1
        \\contextDestroyed C2
        \\lifecycle init L1 F1
        \\frameNavigated Navigation F1 L1 /f2
        \\contextCreated C3 F1
        \\lifecycle DOMContentLoaded L1 F1
        \\lifecycle load L1 F1
        \\frameStoppedLoading F1
    , .{});
    try expectRefused(&f, waiting, "Execution context was destroyed.", "Page.frameNavigated", from);
    // The page's own document takes its frames with it, and nothing is said of
    // each: the client forgets them as the page navigates.
    try f.navigate("/nested");
    try f.skip();
    try f.navigate("/b");
    try testing.expectEqualStrings("", try f.heard(.{ .methods = &.{ "frameDetached", "contextDestroyed" } }));
    // A frame that goes as it loads has stopped loading.
    try afresh(&f);
    try f.run("{ const f = document.createElement('iframe'); f.src = '/f3'; document.body.append(f); f.remove(); } ''");
    try f.expectHeard(
        \\frameAttached F1
        \\frameRequestedNavigation initialFrameNavigation F1 /f3
        \\frameStartedNavigating differentDocument F1 L2 /f3
        \\frameStartedLoading F1
        \\frameStoppedLoading F1
        \\frameDetached F1
    , .{ .methods = &.{"frame"} });
}

test "a frame with no address goes to about:blank as it is inserted, with a loader of its own, and has loaded before the insertion is over; one on its way to a page says nothing of its about:blank" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try afresh(&f);
    try f.run("document.body.append(document.createElement('iframe')); frames[0].seen = 1, ''");
    try f.expectHeard(
        \\frameAttached F1
        \\lifecycle init L1 F1
        \\frameRequestedNavigation initialFrameNavigation F1 about:blank
        \\lifecycle init L2 F1
        \\frameNavigated Navigation F1 L2 about:blank
        \\frameStartedLoading F1
        \\contextCreated C1 F1
        \\lifecycle DOMContentLoaded L2 F1
        \\lifecycle load L2 F1
        \\frameStoppedLoading F1
    , .{});
    // The frame tree names that loader.
    const tree = try f.call("Page.getFrameTree", "{}");
    const navigated = f.rec.at(f.rec.eventIndex("Page.frameNavigated", f.session, 0, &.{.{ .path = "params.frame.url", .equals = "about:blank" }}) orelse return error.NoFrameNavigated);
    try testing.expectEqualStrings(cdp.stringAt(navigated, "params.frame.loaderId").?, cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.loaderId").?);
    // It goes on as any frame does, and goes away as one.
    try afresh(&f);
    try f.run("frames[0].location = '/f1', ''");
    try f.expectHeard(
        \\frameRequestedNavigation scriptInitiated F1 /f1
        \\frameStartedNavigating differentDocument F1 L1 /f1
        \\frameStartedLoading F1
        \\contextDestroyed C1
        \\lifecycle init L1 F1
        \\frameNavigated Navigation F1 L1 /f1
        \\contextCreated C2 F1
        \\lifecycle DOMContentLoaded L1 F1
        \\lifecycle load L1 F1
        \\frameStoppedLoading F1
    , .{});
    // The parser's, in the middle of its page's load. (L2 is of the init before
    // the frame's navigation.)
    try afresh(&f);
    try f.navigate("/blank");
    try f.expectHeard(
        \\frameStartedNavigating differentDocument F1 L1 /blank
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L1 /blank
        \\frameAttached F2
        \\frameRequestedNavigation initialFrameNavigation F2 about:blank
        \\frameNavigated Navigation F2 L3 about:blank
        \\frameStartedLoading F2
        \\frameStoppedLoading F2
        \\frameStoppedLoading F1
    , .{ .methods = &.{"frame"} });
    // One that has an address passes by its about:blank.
    try afresh(&f);
    try f.run("{ const f = document.createElement('iframe'); f.src = '/f2'; document.body.append(f); } ''");
    try f.expectHeard(
        \\frameAttached F1
        \\frameRequestedNavigation initialFrameNavigation F1 /f2
        \\frameStartedNavigating differentDocument F1 L2 /f2
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L2 /f2
        \\frameStoppedLoading F1
    , .{ .methods = &.{"frame"} });
}

test "the commands that wait in a page that is left, its own and its frames', are refused as Chrome refuses them, whether the page is kept or not" {
    for ([_]usize{ 8, 0 }) |cache| {
        var f: Fixture = .{};
        try f.start(.{ .back_forward_cache_size = cache }, &pages);
        defer f.stop();
        try f.enable();
        try f.navigate("/framed");
        const arena = f.arena_state.allocator();
        const own = try f.rec.send("Runtime.evaluate", "{\"expression\":\"new Promise(() => {})\",\"awaitPromise\":true}", f.session);
        const waiting = try std.mem.concat(arena, i64, &.{ &.{own}, try waitIn(&f, try frameContexts(&f)) });
        const from = f.rec.log.items.len;
        try f.navigate("/b");
        try expectRefused(&f, waiting, "Inspected target navigated or closed", "Runtime.executionContextsCleared", from);
        // Each once.
        for (waiting) |command| {
            var answers: usize = 0;
            for (f.rec.log.items) |message| if (cdp.at(message.value, "id")) |id| {
                answers += @intFromBool(id == .integer and id.integer == command);
            };
            try testing.expectEqual(1, answers);
        }
    }
}

test "a navigation inside a document starts and ends as one does that loads, unless the document loads still; a traversal and Page.navigate have an id of their own for it" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/a");
    try afresh(&f);
    try f.run("history.pushState(1, '', '/a?1'), ''");
    try f.expectHeard(
        \\frameStartedLoading F1
        \\navigatedWithinDocument historyApi /a?1
        \\frameStoppedLoading F1
    , .{});
    try f.run("history.back()");
    try f.expectHeard(
        \\frameStartedNavigating historySameDocument F1 L1 /a
        \\frameStartedLoading F1
        \\navigatedWithinDocument fragment /a
        \\frameStoppedLoading F1
    , .{});
    try f.run("location.hash = 'x', ''");
    try f.expectHeard(
        \\frameStartedLoading F1
        \\navigatedWithinDocument fragment /a#x
        \\frameStoppedLoading F1
    , .{});
    try f.goToEntry(-1);
    try f.expectHeard(
        \\frameStartedNavigating historySameDocument F1 L2 /a
        \\frameStartedLoading F1
        \\navigatedWithinDocument fragment /a
        \\frameStoppedLoading F1
    , .{});
    const from = f.rec.log.items.len;
    try f.navigate("/a#y");
    try f.expectHeard(
        \\frameStartedNavigating sameDocument F1 L3 /a#y
        \\frameStartedLoading F1
        \\navigatedWithinDocument fragment /a#y
        \\frameStoppedLoading F1
    , .{});
    // Page.navigate answers in between.
    const started = f.rec.eventIndex("Page.frameStartedLoading", f.session, from, &.{}).?;
    const within = f.rec.eventIndex("Page.navigatedWithinDocument", f.session, from, &.{}).?;
    var answered: usize = 0;
    for (f.rec.log.items[started..within]) |message| answered += @intFromBool(cdp.at(message.value, "result.frameId") != null);
    try testing.expectEqual(1, answered);
    // While the document loads, its navigations are a part of that.
    try f.navigate("/late");
    try f.expectHeard(
        \\frameStartedNavigating differentDocument F1 L4 /late
        \\frameStartedLoading F1
        \\frameNavigated Navigation F1 L4 /late
        \\navigatedWithinDocument historyApi /late?1
        \\navigatedWithinDocument fragment /late?1#x
        \\navigatedWithinDocument historyApi /late?2
        \\frameStoppedLoading F1
    , .{ .methods = &.{ "frame", "navigated" } });
}

test "a navigation that the navigation API intercepts goes on until its handler is done, or another begins" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/api");
    try afresh(&f);
    for ([_]struct { []const u8, []const u8 }{
        .{ "location.href = '/x1', ''", "/x1" },
        .{ "history.pushState(1, '', '/x2'), ''", "/x2" },
        .{ "navigation.reload(), ''", "/x2" },
    }) |case| {
        _ = try f.evaluate(case[0]);
        _ = try f.rec.awaitEvent("Page.frameStoppedLoading", f.session, f.told, &.{});
        try f.expectHeard(try std.fmt.allocPrint(f.arena_state.allocator(),
            \\frameStartedLoading F1
            \\navigatedWithinDocument other {s}
            \\frameStoppedLoading F1
        , .{case[1]}), .{});
    }
    _ = try f.evaluate("history.back()");
    _ = try f.rec.awaitEvent("Page.frameStoppedLoading", f.session, f.told, &.{});
    try f.expectHeard(
        \\frameStartedNavigating historySameDocument F1 L1 /x1
        \\frameStartedLoading F1
        \\navigatedWithinDocument other /x1
        \\frameStoppedLoading F1
    , .{});
    _ = try f.evaluate("location.href = '/x3'; location.href = '/x4', ''");
    const second = try f.rec.awaitEvent("Page.navigatedWithinDocument", f.session, f.told, &.{.{ .path = "params.url", .equals = try std.fmt.allocPrint(f.arena_state.allocator(), "{s}/x4", .{f.origin}) }});
    _ = try f.rec.awaitEvent("Page.frameStoppedLoading", f.session, second, &.{});
    try f.expectHeard(
        \\frameStartedLoading F1
        \\navigatedWithinDocument other /x3
        \\frameStoppedLoading F1
        \\frameStartedLoading F1
        \\navigatedWithinDocument other /x4
        \\frameStoppedLoading F1
    , .{});
}

test "document.open() is no navigation: the frames of the document go, and then it says so itself" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/framed");
    try afresh(&f);
    try f.run("{ const d = frames[0].document; d.open(); d.write('<p>x'); d.close(); } ''");
    try f.expectHeard(
        \\documentOpened
        \\lifecycle init L1 F1
        \\lifecycle DOMContentLoaded L1 F1
        \\lifecycle load L1 F1
    , .{});
    try afresh(&f);
    try f.run("document.open(); document.write('<p>x'); document.close(), ''");
    try f.expectHeard(
        \\frameDetached F1
        \\contextDestroyed C1
        \\documentOpened
        \\lifecycle init L1 F2
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L1 F2
        \\loadEventFired
        \\lifecycle load L1 F2
    , .{});
}

test "what in a document asked for a navigation" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    for ([_]struct { []const u8, []const u8 }{
        .{ "document.getElementById('a').click()", "anchorClick F1 /a" },
        .{ "document.getElementById('b').click()", "anchorClick F1 /b" },
        .{ "document.getElementById('i').click()", "anchorClick F2 /f2" },
        .{ "document.getElementById('s').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })), ''", "anchorClick F1 /a" },
        .{ "document.getElementById('r').click()", "anchorClick F1 /a" },
        .{ "document.getElementById('g').submit()", "formSubmissionGet F1 /a?q=" },
        .{ "document.getElementById('p').submit()", "formSubmissionPost F1 /a" },
        .{ "document.getElementById('p').requestSubmit()", "formSubmissionPost F1 /a" },
        .{ "location.href = '/a', ''", "scriptInitiated F1 /a" },
        .{ "location.replace('/a')", "scriptInitiated F1 /a" },
        .{ "location.reload()", "reload F1 /links" },
        .{ "history.go(0)", "reload F1 /links" },
        .{ "open('/a', '_self'), ''", "other F1 /a" },
        .{ "frames[0].open('/f2', '_self'), ''", "other F2 /f2" },
        .{ "navigation.navigate('/a'), ''", "scriptInitiated F1 /a" },
        .{ "navigation.reload(), ''", "scriptInitiated F1 /links" },
        .{ "document.querySelector('iframe').src = '/f3', ''", "scriptInitiated F2 /f3" },
        .{ "document.body.append(Object.assign(document.createElement('iframe'), { src: '/f3' })), ''", "initialFrameNavigation F2 /f3" },
    }) |case| {
        try f.navigate("/links");
        try afresh(&f);
        // The page is F1 and the frame that navigates F2.
        _ = try f.name('F', f.target);
        try f.run(case[0]);
        var lines = std.mem.splitScalar(u8, try f.heard(.{ .methods = &.{"frameRequestedNavigation"} }), '\n');
        try testing.expectEqualStrings(try std.fmt.allocPrint(f.arena_state.allocator(), "frameRequestedNavigation {s}", .{case[1]}), lines.first());
    }
    for ([_]struct { []const u8, []const u8 }{
        .{ "/meta", "metaTagRefresh F1 /a" },
        .{ "/header", "httpHeaderRefresh F1 /a" },
        .{ "/again", "metaTagRefresh F1 /again" },
    }) |case| {
        try f.navigate("/b");
        try afresh(&f);
        try f.navigate(case[0]);
        _ = try f.rec.awaitEvent("Page.frameRequestedNavigation", f.session, f.told, &.{});
        try f.settle();
        try testing.expectEqualStrings(try std.fmt.allocPrint(f.arena_state.allocator(), "frameRequestedNavigation {s}", .{case[1]}), try f.heard(.{ .methods = &.{"frameRequestedNavigation"} }));
    }
}

test "Page.reload that ignores the cache asks for the page, what is in it and its frames past the cache, which has the answers then; its script runs in the one page, and it holds to the loader that it is given" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    const arena = f.arena_state.allocator();
    try f.navigate("/cached");
    try f.navigate("/a");
    _ = try f.site.takeAsked(arena);
    try f.navigate("/cached");
    try testing.expectEqualStrings("", try f.site.takeAsked(arena));
    const Told: Fixture.Only = .{ .methods = &.{ "frameStartedNavigating", "console" } };
    const reload = struct {
        fn reload(of: *Fixture, params: []const u8) ![]u8 {
            try afresh(of);
            _ = try of.call("Page.reload", params);
            _ = try of.rec.awaitEvent("Page.loadEventFired", of.session, of.told, &.{});
            try of.settle();
            return of.site.takeAsked(of.arena_state.allocator());
        }
    }.reload;
    try testing.expectEqualStrings("/cached cache-control: max-age=0 if-none-match: \"1\"\n", try reload(&f, "{}"));
    try f.expectHeard(
        \\frameStartedNavigating reload F1 L1 /cached
        \\console cached runs
        \\frameStartedNavigating differentDocument F2 L3 /framed.html
    , Told);
    const asked = try reload(&f, "{\"ignoreCache\":true}");
    var paths: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, asked, "\n"), '\n');
    while (lines.next()) |line| try paths.append(arena, line);
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    try testing.expectEqualStrings(
        \\/cached pragma: no-cache cache-control: no-cache
        \\/framed.html pragma: no-cache cache-control: no-cache
        \\/s.js pragma: no-cache cache-control: no-cache
    , try std.mem.join(arena, "\n", paths.items));
    try f.expectHeard(
        \\frameStartedNavigating reloadBypassingCache F1 L1 /cached
        \\console cached runs
        \\frameStartedNavigating reloadBypassingCache F2 L3 /framed.html
    , Told);
    try testing.expectEqualStrings("/cached cache-control: max-age=0 if-none-match: \"1\"\n", try reload(&f, "{\"scriptToEvaluateOnLoad\":\"console.log('injected')\"}"));
    try f.expectHeard(
        \\frameStartedNavigating reload F1 L1 /cached
        \\console injected
        \\console cached runs
        \\frameStartedNavigating differentDocument F2 L3 /framed.html
        \\console injected
    , Told);
    _ = try reload(&f, "{}");
    try f.expectHeard(
        \\frameStartedNavigating reload F1 L1 /cached
        \\console cached runs
        \\frameStartedNavigating differentDocument F2 L3 /framed.html
    , Told);
    const refused = f.rec.at(try f.rec.awaitResponse(try f.rec.send("Page.reload", "{\"loaderId\":\"nobody\"}", f.session)));
    try testing.expectEqual(-32602, cdp.at(refused, "error.code").?.integer);
    try testing.expectEqualStrings("Reload was discarded because the page already navigated", cdp.stringAt(refused, "error.message").?);
    const tree = try f.call("Page.getFrameTree", "{}");
    _ = try reload(&f, try std.fmt.allocPrint(arena, "{{\"loaderId\":\"{s}\"}}", .{cdp.stringAt(tree, "frameTree.frame.loaderId").?}));
    try testing.expect(std.mem.startsWith(u8, try f.heard(Told), "frameStartedNavigating reload F1 "));
}
