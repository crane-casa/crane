//! The tabs that a page opens to a client that waits for each of them (GitHub #1245):
//! Playwright's and Puppeteer's popups. Both have every new tab attached with
//! `waitForDebuggerOnStart`, send it all that they have for it - user agent, headers,
//! routes, scripts - and then let it go (Runtime.runIfWaitingForDebugger). Playwright waits
//! for no answer between (packages/playwright-core/src/server/chromium/crPage.ts,
//! FrameSession._initialize).
//!
//! What is asked and told is Chrome for Testing 160.0.8195.19's
//! (wpt-results/lanes/cmds1/evidence/popups/popup2-chrome160.txt).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><a target=_blank href=/popup>link</a><form target=_blank action=/popup></form>", "" },
    // It says what it finds as it begins.
    .{ "/popup", "<!doctype html><title>popup</title><script>first = [navigator.userAgent, `${innerWidth}x${innerHeight}`, navigator.onLine, typeof injected, opener ? 'an opener' : 'no opener'].join()</script>", "" },
    .{ "/named", "<!doctype html><title>named</title><script>first = ['ontouchstart' in window, 'ontouchstart' in document, 'ontouchstart' in document.documentElement, 'ontouchstart' in document.createElement('p'), 'ontouchstart' in document.createElementNS('http://www.w3.org/2000/svg', 'g'), 'orientation' in window, navigator.maxTouchPoints].join()</script>", "" },
    .{ "/worker.js", "onmessage = () => { for (let i = 1; i <= 3; i++) postMessage(i); fetch('/posted') }", "" },
    .{ "/posted", "", "" },
};

/// The page at /page, whose client is given every new tab and has it wait.
fn start(fx: *events.Fixture) !Tab {
    try fx.start(.{}, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    try page.go("/page");
    _ = try Tab.browser(fx).ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true });
    return page;
}

/// The page runs `script` as after a press of the user's, and the client goes on.
fn begins(page: Tab, script: []const u8) !i64 {
    return page.tell("Runtime.evaluate", .{ .expression = script, .userGesture = true, .returnByValue = true });
}

fn result(page: Tab, id: i64) ![]const u8 {
    const answer = page.fx.rec.at(try page.answerAt(id));
    return cdp.stringAt(answer, "result.result.value") orelse {
        std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
        return error.NoValue;
    };
}

/// The tab that the client is given at or after `from`, and that waits for it.
fn given(fx: *events.Fixture, from: usize) !Tab {
    const told = fx.rec.at(try Tab.browser(fx).hears("Target.attachedToTarget", from, &.{.{ .path = "params.waitingForDebugger", .equals = "true" }}));
    return .{ .fx = fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
}

fn letGo(popup: Tab) !void {
    _ = try popup.answerAt(try popup.tell("Runtime.runIfWaitingForDebugger", .{}));
}

/// What a client has for a tab: `Page.enable` first, and the words of the last script last.
const Setup = struct {
    ids: [10]i64,

    fn send(popup: Tab) !Setup {
        return .{ .ids = .{
            try popup.tell("Page.enable", .{}),
            try popup.tell("Page.getFrameTree", .{}),
            try popup.tell("Page.setLifecycleEventsEnabled", .{ .enabled = true }),
            try popup.tell("Runtime.enable", .{}),
            try popup.tell("Page.addScriptToEvaluateOnNewDocument", .{ .source = "injected = 123" }),
            try popup.tell("Network.enable", .{}),
            try popup.tell("Network.setExtraHTTPHeaders", .{ .headers = .{ .@"x-from" = "client" } }),
            try popup.tell("Emulation.setUserAgentOverride", .{ .userAgent = "cmds1" }),
            try popup.tell("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 500, .deviceScaleFactor = 1, .mobile = false }),
            try popup.tell("Runtime.evaluate", .{ .expression = "[location.href, document.readyState].join()" }),
        } };
    }

    /// Each is answered in its turn, by the tab's empty first document: where the last
    /// answer is.
    fn answered(self: Setup, popup: Tab) !usize {
        var last: usize = 0;
        for (self.ids) |id| {
            const at = try popup.answerAt(id);
            try testing.expect(at > last);
            last = at;
        }
        const rec = &popup.fx.rec;
        try testing.expectEqualStrings("about:blank,complete", cdp.stringAt(rec.at(last), "result.result.value").?);
        try testing.expectEqualStrings("", cdp.stringAt(rec.at(try popup.answerAt(self.ids[1])), "result.frameTree.frame.url").?);
        return last;
    }
};

test "a popup whose client emulates touch or a phone has the names of it before open() returns, and in its first page" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    // The window's own, a document's and an element's; and those of a phone.
    const names = "(w => ['ontouchstart' in w, 'ontouchstart' in w.document, 'ontouchstart' in w.document.documentElement, 'ontouchstart' in w.document.createElement('p'), 'ontouchstart' in w.document.createElementNS('http://www.w3.org/2000/svg', 'g'), 'orientation' in w, w.navigator.maxTouchPoints].join())";
    for ([_]struct { touch: bool, phone: bool, want: []const u8 }{
        .{ .touch = true, .phone = false, .want = "true,true,true,true,true,false,5" },
        .{ .touch = false, .phone = true, .want = "false,false,false,false,false,true,0" },
        .{ .touch = true, .phone = true, .want = "true,true,true,true,true,true,5" },
        .{ .touch = false, .phone = false, .want = "false,false,false,false,false,false,0" },
    }) |case| for ([_][]const u8{ "''", "'/named'" }) |address| {
        errdefer std.debug.print("{any} {s}\n", .{ case, address });
        const from = fx.rec.log.items.len;
        const opens = try begins(page, try page.format("w = open({s}); w.said = {s}(w)", .{ address, names }));
        const popup = try given(&fx, from);
        _ = try popup.tell("Page.enable", .{});
        // A script of the client's, in a world of its own, which it may have made before.
        const tree = try popup.ok("Page.getFrameTree", .{});
        const world = try popup.ok("Page.createIsolatedWorld", .{ .frameId = cdp.stringAt(tree, "frameTree.frame.id").?, .worldName = "the client's" });
        if (case.touch) _ = try popup.ok("Emulation.setTouchEmulationEnabled", .{ .enabled = true, .maxTouchPoints = 5 });
        if (case.phone) _ = try popup.ok("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 500, .deviceScaleFactor = 1, .mobile = true });
        // No promise is waited for here: open() is on the stack, and no reaction runs under it.
        const said = try popup.ok("Runtime.evaluate", .{ .expression = names ++ "(window)", .contextId = cdp.at(world, "executionContextId").?.integer, .returnByValue = true });
        try testing.expectEqualStrings(case.want, cdp.stringAt(said, "result.value") orelse return error.NoValue);
        try letGo(popup);
        try testing.expectEqualStrings(case.want, try result(page, opens));
        if (address.len > 2) {
            _ = try popup.hears("Page.loadEventFired", from, &.{});
            try popup.expect(try popup.format("{s} {s}", .{ case.want, case.want }), "first + ' ' + " ++ names ++ "(window)");
        }
        _ = try Tab.browser(&fx).ok("Target.closeTarget", .{ .targetId = popup.target });
    };
}

/// What the client heard of the popup's pages, and nothing of its contexts.
const of_its_pages = [_][]const u8{ "frame", "lifecycle", "domContentEventFired", "loadEventFired" };

test "what a client has for a popup is there before the popup's first request" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    testing.allocator.free(try fx.site.takeAsked(testing.allocator));
    const from = fx.rec.log.items.len;
    const opens = try begins(page, "open('/popup') ? 'a window' : 'none'");
    const popup = try given(&fx, from);
    const setup: Setup = try .send(popup);
    const goes = try popup.tell("Runtime.runIfWaitingForDebugger", .{});
    // It is answered after all of them, then the tab navigates, and open() returns.
    try testing.expect(try popup.answerAt(goes) > try setup.answered(popup));
    try testing.expect(try popup.hears("Page.frameStartedNavigating", from, &.{}) > try popup.answerAt(goes));
    try testing.expectEqualStrings("a window", try result(page, opens));
    try testing.expect(try page.answerAt(opens) > try popup.answerAt(goes));
    _ = try popup.hears("Page.frameStoppedLoading", from, &.{});
    try popup.expect("cmds1,400x500,true,number,an opener", "first");
    const asked = try fx.site.takeAsked(testing.allocator);
    defer testing.allocator.free(asked);
    try testing.expectEqualStrings("/popup x-from: client\n", asked);
    fx.told = from;
    try testing.expectEqualStrings(
        \\lifecycle commit L1 F1
        \\frameRequestedNavigation other F1 /popup
        \\frameStartedNavigating differentDocument F1 L2 /popup
        \\frameStartedLoading F1
        \\lifecycle init L2 F1
        \\frameNavigated Navigation F1 L2 /popup
        \\domContentEventFired
        \\lifecycle DOMContentLoaded L2 F1
        \\loadEventFired
        \\lifecycle load L2 F1
        \\frameStoppedLoading F1
    , try fx.heard(.{ .session = popup.session, .methods = &of_its_pages }));
    // Before its first page a tab that a page opened has no URL, for a client.
    const told = fx.rec.at(try Tab.browser(&fx).hears("Target.attachedToTarget", from, &.{}));
    try testing.expectEqualStrings("", cdp.stringAt(told, "params.targetInfo.url").?);
    try testing.expectEqualStrings("", cdp.stringAt(told, "params.targetInfo.title").?);
}

test "a popup that stays at about:blank has its client's script when open() returns" {
    for ([_][]const u8{ "open()", "open('about:blank')", "open('about:blank#here', 'named')" }) |opening| {
        errdefer std.debug.print("{s}\n", .{opening});
        var fx: events.Fixture = .{};
        const page = try start(&fx);
        defer fx.stop();
        const from = fx.rec.log.items.len;
        const opens = try begins(page, try page.format("{{ const w = {s}; w.document.title = 'mine'; String(w.injected) }}", .{opening}));
        const popup = try given(&fx, from);
        const setup: Setup = try .send(popup);
        const goes = try popup.tell("Runtime.runIfWaitingForDebugger", .{});
        try testing.expect(try popup.answerAt(goes) > try setup.answered(popup));
        try testing.expectEqualStrings("123", try result(page, opens));
        try testing.expect(try page.answerAt(opens) > try popup.answerAt(goes));
        _ = try popup.hears("Page.frameStoppedLoading", from, &.{});
        try popup.expect("mine", "document.title");
        fx.told = from;
        const heard = try fx.heard(.{ .session = popup.session, .methods = &of_its_pages });
        const url = if (std.mem.indexOf(u8, opening, "#here") != null) "about:blank#here" else "about:blank";
        try testing.expectEqualStrings(try page.format(
            \\lifecycle commit L1 F1
            \\frameRequestedNavigation other F1 {s}
            \\lifecycle init L2 F1
            \\frameNavigated Navigation F1 L2 about:blank
            \\frameStartedLoading F1
            \\domContentEventFired
            \\lifecycle DOMContentLoaded L2 F1
            \\loadEventFired
            \\lifecycle load L2 F1
            \\frameStoppedLoading F1
        , .{url}), heard);
    }
}

test "a popup that no script holds keeps none waiting, and its first request waits all the same" {
    for ([_][]const u8{ "document.querySelector('a').click(); 'on'", "document.querySelector('form').submit(); 'on'", "open('/popup', '', 'noopener') ?? 'on'" }) |opening| {
        errdefer std.debug.print("{s}\n", .{opening});
        var fx: events.Fixture = .{};
        const page = try start(&fx);
        defer fx.stop();
        testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        const from = fx.rec.log.items.len;
        const opens = try begins(page, opening);
        const popup = try given(&fx, from);
        try testing.expectEqualStrings("on", try result(page, opens));
        const setup: Setup = try .send(popup);
        _ = try setup.answered(popup);
        const early = try fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(early);
        try testing.expectEqualStrings("", early);
        try letGo(popup);
        _ = try popup.hears("Page.frameStoppedLoading", from, &.{});
        try popup.expect("cmds1,400x500,true,number,no opener", "first");
    }
}

test "a client answers a popup's first request in its server's place, and has it offline from the start" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    testing.allocator.free(try fx.site.takeAsked(testing.allocator));
    var from = fx.rec.log.items.len;
    const opens = try begins(page, "String(!!open('/popup'))");
    const popup = try given(&fx, from);
    _ = try popup.tell("Fetch.enable", .{});
    _ = try popup.tell("Runtime.runIfWaitingForDebugger", .{});
    const paused = fx.rec.at(try popup.hears("Fetch.requestPaused", from, &.{}));
    try testing.expectEqualStrings("true", try result(page, opens));
    // "<title>routed</title>".
    _ = try popup.ok("Fetch.fulfillRequest", .{ .requestId = cdp.stringAt(paused, "params.requestId").?, .responseCode = 200, .responseHeaders = &[_]struct { name: []const u8, value: []const u8 }{.{ .name = "content-type", .value = "text/html" }}, .body = "PHRpdGxlPnJvdXRlZDwvdGl0bGU+" });
    try popup.expect("routed", "new Promise(done => { const see = () => document.title ? done(document.title) : setTimeout(see); see() })");
    from = fx.rec.log.items.len;
    _ = try begins(page, "String(!!open('/popup'))");
    const offline = try given(&fx, from);
    _ = try offline.tell("Network.enable", .{});
    _ = try offline.tell("Network.emulateNetworkConditions", .{ .offline = true, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
    _ = try offline.tell("Runtime.runIfWaitingForDebugger", .{});
    const failed = fx.rec.at(try offline.hears("Network.loadingFailed", from, &.{}));
    try testing.expectEqualStrings("net::ERR_INTERNET_DISCONNECTED", cdp.stringAt(failed, "params.errorText").?);
    const asked = try fx.site.takeAsked(testing.allocator);
    defer testing.allocator.free(asked);
    try testing.expectEqualStrings("", asked);
}

test "open() returns when nobody waits for its popup any more" {
    for ([_]enum { detached, closed, asked_to_close }{ .detached, .closed, .asked_to_close }) |how| {
        errdefer std.debug.print("{t}\n", .{how});
        var fx: events.Fixture = .{};
        const page = try start(&fx);
        defer fx.stop();
        const client: Tab = .browser(&fx);
        const from = fx.rec.log.items.len;
        const opens = try begins(page, "opened = open('/popup'); 'returned'");
        const popup = try given(&fx, from);
        _ = switch (how) {
            .detached => try popup.detach(),
            .closed => try client.ok("Target.closeTarget", .{ .targetId = popup.target }),
            .asked_to_close => try popup.answerAt(try popup.tell("Page.close", .{})),
        };
        try testing.expectEqualStrings("returned", try result(page, opens));
        if (how == .detached) {
            try testing.expect(fx.site.awaitAsked("/popup"));
        } else {
            _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = popup.session }});
            try page.expect("true", "opened.closed");
        }
        try page.expect("page", "document.title");
    }
}

test "a page that waits in open() is closed, and its popup is its client's still" {
    for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        var fx: events.Fixture = .{};
        const page = try start(&fx);
        defer fx.stop();
        const client: Tab = .browser(&fx);
        const from = fx.rec.log.items.len;
        _ = try begins(page, "open('/popup').injected = 1");
        const popup = try given(&fx, from);
        if (method[0] == 'T') {
            _ = try client.ok(method, .{ .targetId = page.target });
        } else _ = try page.tell(method, .{});
        _ = try client.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = page.session }});
        const setup: Setup = try .send(popup);
        _ = try setup.answered(popup);
        try letGo(popup);
        _ = try popup.hears("Page.loadEventFired", from, &.{});
        try popup.expect("cmds1,400x500,true,number,no opener", "first");
    }
}

test "a popup goes when the last client that waits for it has let it go, or has gone" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    const other = try cdp.Client.openWebSocket(testing.allocator, fx.server.port, try page.format("/devtools/browser/{s}", .{fx.server.browser_id.slice()}), null);
    var other_is_there = true;
    defer if (other_is_there) other.close();
    (try other.call("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", "")).deinit();
    for ([_]bool{ true, false }) |lets_go| {
        testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        const from = fx.rec.log.items.len;
        const opens = try begins(page, "String(!!open('/popup'))");
        const popup = try given(&fx, from);
        const others = while (true) {
            const told = try other.waitEvent("Target.attachedToTarget");
            if (cdp.at(told.value, "params.waitingForDebugger").?.bool) break told;
            told.deinit();
        };
        defer others.deinit();
        const session = cdp.stringAt(others.value, "params.sessionId").?;
        // One of the two has let it go.
        try letGo(popup);
        (try other.call("Runtime.evaluate", "{\"expression\":\"1\"}", session)).deinit();
        try testing.expectEqual(null, fx.rec.responseIndex(opens));
        const early = try fx.site.takeAsked(testing.allocator);
        defer testing.allocator.free(early);
        try testing.expectEqualStrings("", early);
        if (lets_go) {
            (try other.call("Runtime.runIfWaitingForDebugger", "{}", session)).deinit();
        } else {
            other_is_there = false;
            other.close();
        }
        try testing.expectEqualStrings("true", try result(page, opens));
        try testing.expect(fx.site.awaitAsked("/popup"));
    }
}

test "what a worker tells a page that waits in open() comes after open(), in order" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.run("said = []; worker = new Worker('/worker.js'); worker.onmessage = e => said.push(e.data); setTimeout(() => said.push('a timer'))");
    try page.expect("a timer", "new Promise(done => setTimeout(() => done(said.splice(0))))");
    const from = fx.rec.log.items.len;
    const opens = try begins(page, "worker.postMessage(''); Promise.resolve().then(() => said.push('a microtask')); open('/popup'); said.push('open()'); said.join()");
    const popup = try given(&fx, from);
    try testing.expect(fx.site.awaitAsked("/posted"));
    try letGo(popup);
    try testing.expectEqualStrings("open()", try result(page, opens));
    try page.expect("open(),a microtask,1,2,3", "new Promise(done => { const see = () => said.length == 5 ? done(said) : setTimeout(see); see() })");
}

test "a client that takes no page has none wait" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try Tab.browser(&fx).ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = true, .flatten = true, .filter = &[_]struct { type: []const u8 }{.{ .type = "service_worker" }} });
    try testing.expectEqualStrings("true", try result(page, try begins(page, "String(!!open('/popup'))")));
    try testing.expect(fx.site.awaitAsked("/popup"));
    // Nor one that it makes itself (GitHub #1334).
    const own = try page.opened("/page", null);
    _ = try own.ok("Network.enable", .{});
    try own.expect("page", "document.title");
}

test "a client reads a context's cookies while its page stands at a breakpoint" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const client: Tab = .browser(&fx);
    try page.go("/page");
    _ = try page.ok("Debugger.enable", .{});
    const from = fx.rec.log.items.len;
    const stands = try begins(page, "document.cookie = 'at=the breakpoint'; debugger; document.cookie");
    _ = try page.hears("Debugger.paused", from, &.{});
    const cookies = fx.rec.at(try client.answerAt(try client.tell("Storage.getCookies", .{})));
    try testing.expectEqualStrings("the breakpoint", cdp.stringAt(cdp.at(cookies, "result.cookies").?.array.items[0], "value").?);
    _ = try client.answerAt(try client.tell("Storage.setCookies", .{ .cookies = &[_]struct { name: []const u8, value: []const u8, url: []const u8 }{.{ .name = "at", .value = "home", .url = fx.origin }} }));
    _ = try client.answerAt(try client.tell("Browser.grantPermissions", .{ .origin = fx.origin, .permissions = &[_][]const u8{"geolocation"} }));
    _ = try client.answerAt(try client.tell("Browser.setDownloadBehavior", .{ .behavior = "deny" }));
    try testing.expectEqual(null, fx.rec.responseIndex(stands));
    _ = try page.ok("Debugger.resume", .{});
    try testing.expectEqualStrings("at=home", try result(page, stands));
}
