//! How frames, contexts and sessions begin and end for a client (GitHub #1346, #1347, #1348, #1349, #1351): Playwright takes what it is
//! told of a context's end for a navigation, asks for a node in the context of another frame, and knows an element's frame by its
//! document's root. Each was asked of Chrome 160: wpt-results/lanes/cmds1/evidence/ends/ends-chrome160.txt.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/p", "<!doctype html><title>p</title><p>p", "" },
    .{ "/frame", "<!doctype html><title>frame</title><p>frame", "" },
    .{ "/bye", "<!doctype html><title>bye</title><script>addEventListener('pagehide', () => console.log('pagehide'))</script>", "" },
    .{ "/slow", "", "" },
};

/// The page has loaded.
const loaded = "new Promise(done => document.readyState === 'complete' ? done('loaded') : addEventListener('load', () => done('loaded')))";

/// The methods of the events that `tab`'s session has heard in the log from `from` to `to`, but those of requests that are not in
/// `requests`: a page's icon is loaded when it is.
fn heard(tab: Tab, from: usize, to: usize, requests: []const []const u8) ![]const u8 {
    var list: std.ArrayList(u8) = .empty;
    next: for (from..to) |i| {
        const event = tab.fx.rec.at(i);
        const method = cdp.stringAt(event, "method") orelse continue;
        if (!std.mem.eql(u8, cdp.stringAt(event, "sessionId") orelse "", tab.session)) continue;
        if (cdp.stringAt(event, "params.requestId")) |id| {
            for (requests) |request| {
                if (std.mem.eql(u8, id, request)) break;
            } else continue :next;
        }
        try list.print(tab.fx.arena_state.allocator(), "{s} ", .{method});
    }
    return list.items;
}

test "a page that is closed is told of until its documents have been left, and its commands have no answer" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const opener: Tab = .first(&fx);
    try opener.go("/p");
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    for ([_][]const u8{ "Page.close", "Target.closeTarget" }) |how| for ([_]bool{ false, true }) |by_page| {
        errdefer std.debug.print("{s}, opened by a {s}\n", .{ how, if (by_page) "page" else "client" });
        const page = if (by_page) popup: {
            try opener.expect("true", "open('/bye') !== null");
            break :popup try opener.popup("/bye");
        } else try opener.opened("/bye", null);
        const both = [_]Tab{ page, try page.another() };
        for (both) |tab| for ([_][]const u8{ "Runtime.enable", "Network.enable" }) |method| {
            _ = try tab.ok(method, .{});
        };
        try page.expect("loaded", loaded);
        fx.site.hold("/slow");
        const before = fx.rec.log.items.len;
        const waits = [_]i64{
            try page.begin("new Promise(() => {})"),
            // (Past the cache, where the second of two requests for one URL waits for the first.)
            try page.begin("fetch('/slow', { cache: 'no-store' }).then(() => 'answered', () => 'failed')"),
            // A frame's documents are left before the page's.
            try page.begin("(f => { document.body.append(f); return f.contentWindow.fetch('/slow', { cache: 'no-store' }).then(() => 'answered', () => 'failed'); })(document.createElement('iframe'))"),
        };
        var requests: [2][]const u8 = undefined;
        var at = before;
        for (&requests) |*request| {
            at = 1 + try page.hears("Network.requestWillBeSent", at, &.{.{ .path = "params.request.url", .equals = try page.format("{s}/slow", .{fx.origin}) }});
            request.* = cdp.stringAt(fx.rec.at(at - 1), "params.requestId").?;
        }
        for (both) |tab| for (requests) |request| {
            _ = try tab.hears("Network.requestWillBeSentExtraInfo", before, &.{.{ .path = "params.requestId", .equals = request }});
        };
        const from = fx.rec.log.items.len;
        if (how[0] == 'P') _ = try page.tell("Page.close", .{}) else _ = try browser.tell("Target.closeTarget", .{ .targetId = page.target });
        const to = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        fx.site.letGo();
        for (both) |tab| {
            try testing.expectEqualStrings("Runtime.consoleAPICalled ", try heard(tab, from, to, &requests));
            _ = try browser.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = tab.session }});
        }
        for (waits) |id| try testing.expectEqual(null, fx.rec.responseIndex(id));
    };
}

test "a command whose script is running as its page is closed has no answer" {
    // (No page here has anything to do for its end, and what runs never comes to one.)
    var fx: events.Fixture = .{ .close_wait_ms = 1 };
    try fx.start(.{ .jobs_wait_ms = 50 }, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const opener: Tab = .first(&fx);
    try opener.go("/p");
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    // With an agent of its own, and beside another tab of the same Browser.
    for ([_]bool{ false, true }) |shares| for ([_][]const u8{
        "console.log('runs'); for (;;) (() => 0)();",
        "Promise.resolve().then(() => { console.log('runs'); for (;;) (() => 0)(); })",
        "(function f() { console.log('runs'); try { for (;;) (() => 0)(); } finally { f(); } })()",
    }) |script| {
        errdefer std.debug.print("{s}{s}\n", .{ script, if (shares) ", beside another tab" else "" });
        const page = if (shares) try opener.beside("/p") else try opener.opened("/p", null);
        const other = try page.another();
        for ([_]Tab{ page, other }) |tab| _ = try tab.ok("Runtime.enable", .{});
        const from = fx.rec.log.items.len;
        const ids = [_]i64{ try page.tell("Runtime.evaluate", .{ .expression = script, .awaitPromise = true }), try other.tell("Runtime.evaluate", .{ .expression = "1" }) };
        _ = try page.hears("Runtime.consoleAPICalled", from, &.{});
        _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target });
        _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
        _ = try browser.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        for (ids) |id| try testing.expectEqual(null, fx.rec.responseIndex(id));
        // The tab beside it is as it was.
        try opener.expect("2", "1 + 1");
    };
}

test "the end of a session on the browser is told as any other's" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const from = fx.rec.log.items.len;
    const session = cdp.stringAt(try browser.ok("Target.attachToBrowserTarget", .{}), "sessionId").?;
    const its = [_]@import("cdpr_replay.zig").Check{.{ .path = "params.sessionId", .equals = session }};
    const attached = fx.rec.at(try browser.hears("Target.attachedToTarget", from, &its));
    _ = try browser.ok("Target.detachFromTarget", .{ .sessionId = session });
    const detached = fx.rec.at(try browser.hears("Target.detachedFromTarget", from, &its));
    try testing.expectEqualStrings(cdp.stringAt(attached, "params.targetInfo.targetId").?, cdp.stringAt(detached, "params.targetId").?);
}

/// The contexts that a node is asked for in: a frame's own, its isolated world, and one of a client that may reach every origin.
const Contexts = struct {
    ids: [3]i64,
    /// Its document's body.
    body: i64,

    fn of(tab: Tab, main: std.json.Value) !Contexts {
        const frame = cdp.stringAt(main, "auxData.frameId").?;
        const id = cdp.at(main, "id").?.integer;
        const plain = try tab.ok("Page.createIsolatedWorld", .{ .frameId = frame, .worldName = "plain" });
        const every = try tab.ok("Page.createIsolatedWorld", .{ .frameId = frame, .worldName = "every", .grantUniveralAccess = true });
        const object = cdp.stringAt(try tab.ok("Runtime.evaluate", .{ .expression = "document.body", .contextId = id }), "result.objectId").?;
        const node = try tab.ok("DOM.describeNode", .{ .objectId = object });
        return .{
            .ids = .{ id, cdp.at(plain, "executionContextId").?.integer, cdp.at(every, "executionContextId").?.integer },
            .body = cdp.at(node, "node.backendNodeId").?.integer,
        };
    }
};

test "a context is given the node of a document that its window may touch, and null for any other" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    const other = try tab.format("f.src = 'http://localhost:{d}/frame'", .{fx.site.listener.port()});
    const cases = [_]struct { []const u8, bool }{ .{ "f.src = '/frame'", true }, .{ other, false }, .{ "f.setAttribute('sandbox', 'allow-scripts'); f.srcdoc = '<b>its own'", false } };
    for (cases) |case| {
        const make, const reaches = case;
        errdefer std.debug.print("{s}\n", .{make});
        try tab.go("/p");
        try tab.expect("loaded", try tab.format("new Promise(done => {{ const f = document.createElement('iframe'); f.onload = () => done('loaded'); {s}; document.body.append(f) }})", .{make}));
        // Runtime.enable tells every context that there is.
        const from = fx.rec.log.items.len;
        _ = try tab.ok("Runtime.enable", .{});
        const page_context = fx.rec.eventIndex("Runtime.executionContextCreated", tab.session, from, &.{.{ .path = "params.context.auxData.frameId", .equals = tab.target }}).?;
        const frame_context = for (from..fx.rec.log.items.len) |i| {
            const event = fx.rec.at(i);
            if (!std.mem.eql(u8, cdp.stringAt(event, "method") orelse "", "Runtime.executionContextCreated")) continue;
            if (!std.mem.eql(u8, cdp.stringAt(event, "params.context.auxData.frameId").?, tab.target)) break i;
        } else return error.NoFrame;
        const sides = [_]Contexts{ try .of(tab, cdp.at(fx.rec.at(page_context), "params.context").?), try .of(tab, cdp.at(fx.rec.at(frame_context), "params.context").?) };
        for (sides, 0..) |asking, i| for (sides, 0..) |its, j| for (asking.ids, 0..) |id, world| {
            errdefer std.debug.print("the body of {d} in world {d} of {d}\n", .{ j, world, i });
            const object = cdp.at(try tab.ok("DOM.resolveNode", .{ .backendNodeId = its.body, .executionContextId = id }), "object").?;
            try testing.expectEqualStrings("object", cdp.stringAt(object, "type").?);
            try testing.expectEqualStrings(if (i == j or reaches) "node" else "null", cdp.stringAt(object, "subtype").?);
        };
        _ = try tab.ok("Runtime.disable", .{});
    }
}

test "the root of a document names its frame, whichever tab that is in" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/p");
    try tab.expect("true", "(popup = open('/frame')) !== null");
    const popup = try tab.popup("/frame");
    try popup.expect("loaded", loaded);
    try tab.run("frame = document.createElement('iframe'); document.body.append(frame); left = document.createElement('p'); frame.contentWindow.name = 'x'");
    const tree = try tab.ok("Page.getFrameTree", .{});
    const child = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "document.documentElement", tab.target },
        .{ "popup.document.documentElement", popup.target },
        .{ "frame.contentDocument.documentElement", child },
        // What has gone over to the popup's document is the popup's.
        .{ "popup.document.body.appendChild(left).ownerDocument.documentElement", popup.target },
        .{ "popup.document.body", null },
        .{ "new DOMParser().parseFromString('<p>', 'text/html').documentElement", null },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const object = cdp.stringAt(try tab.ok("Runtime.evaluate", .{ .expression = case[0] }), "result.objectId").?;
        const node = cdp.at(try tab.ok("DOM.describeNode", .{ .objectId = object }), "node").?;
        try testing.expectEqualStrings(case[1] orelse "none", cdp.stringAt(node, "frameId") orelse "none");
    }
}

test "the context of a frame whose address is a script is told before the script runs" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    _ = try tab.ok("Runtime.enable", .{});
    for ([_][]const u8{
        "document.body.innerHTML = '<iframe src=\"javascript:console.log(`said`)\"></iframe>'",
        "document.open(); document.write('<iframe src=\"javascript:console.log(`said`)\"></iframe>'); document.close()",
        // Its text is the frame's next document.
        "document.body.innerHTML = '<iframe src=\"javascript:console.log(`said`), `<p>text`\"></iframe>'",
        "frame = document.createElement('iframe'); document.body.append(frame); frame.src = 'javascript:console.log(`said`)'",
    }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        try tab.go("/p");
        const from = fx.rec.log.items.len;
        try tab.run(script);
        const said = try tab.hears("Runtime.consoleAPICalled", from, &.{});
        const context = cdp.at(fx.rec.at(said), "params.executionContextId").?.integer;
        const attached = cdp.stringAt(fx.rec.at(fx.rec.eventIndex("Page.frameAttached", tab.session, from, &.{}).?), "params.frameId").?;
        const created = fx.rec.eventIndex("Runtime.executionContextCreated", tab.session, from, &.{.{ .path = "params.context.auxData.frameId", .equals = attached }}) orelse return error.NoContext;
        try testing.expect(created < said);
        try testing.expectEqual(context, cdp.at(fx.rec.at(created), "params.context.id").?.integer);
        try tab.expect("about:blank", "document.querySelector('iframe').contentWindow.location.href");
    }
}
