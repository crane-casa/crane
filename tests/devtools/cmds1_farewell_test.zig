//! What pages, and other clients, hear when a client closes the browser or disposes of a context (GitHub #1549): each page has its
//! `visibilitychange` and its `pagehide`, and what it sends in them goes out; each client hears of each page's end; and then what they
//! belonged to ends. A page that does not come back from its script or its handler does not hold that up.
//!
//! Chrome 160 the same (wpt-results/lanes/cmds1/evidence/hunt/leaving.py). There a page that loops hears nothing; here its script is
//! stopped first, as for Target.closeTarget. Firefox and Safari do not speak this protocol.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const page_ways = @import("page_ways.zig");
const PagesIn = page_ways.Way;
const all_ways = page_ways.ways;
const tabs = @import("cmds1_tabs.zig");
const Tab = tabs.Tab;

const pages = [_]events.Page{
    .{ "/tells", "<!doctype html><title>tells</title><script>for (const name of ['visibilitychange', 'pagehide']) (name[0] == 'v' ? document : window).addEventListener(name, () => navigator.sendBeacon('/' + name + location.search))</script>", "" },
    .{ "/stays", "<!doctype html><title>stays</title><script>onpagehide = () => { worker.postMessage(0); for (;;) (() => 0)(); }</script>", "" },
    .{ "/goes.js", "onmessage = close; postMessage(0)", "" },
};

/// What a page is at when its end comes.
const States = [_]struct {
    script: []const u8 = "1",
    /// What a client hears once the page is at that.
    hears: ?[]const u8 = null,
    /// The events that the page has the time to send word of.
    tells: []const []const u8 = &.{ "/visibilitychange", "/pagehide" },
    /// A handler of them never returns: the page has the time that a test says (`endIt`), and else longer than any machine takes.
    never_returns: bool = false,
}{
    .{},
    .{ .script = "onbeforeunload = event => event.preventDefault(), 1" },
    .{ .script = "setTimeout(() => alert('?')), 1", .hears = "Page.javascriptDialogOpening" },
    .{ .script = "setTimeout(() => { debugger; }), 1", .hears = "Debugger.paused" },
    .{ .script = "setTimeout(() => { console.log('runs'); for (;;) (() => 0)(); }), 1", .hears = "Runtime.consoleAPICalled" },
    .{ .script = "addEventListener('pagehide', () => { for (;;) (() => 0)(); }), 1", .tells = &.{"/pagehide"}, .never_returns = true },
};

fn enter(page: Tab, state: @TypeOf(States[0])) !void {
    for ([_][]const u8{ "Page.enable", "Runtime.enable", "Debugger.enable" }) |method| _ = try page.ok(method, .{});
    const from = page.fx.rec.log.items.len;
    _ = try page.ok("Runtime.evaluate", .{ .expression = state.script, .userGesture = true });
    if (state.hears) |event| _ = try page.hears(event, from, &.{});
}

/// The pages of these `numbers` come to their end, in a handler of which they stay where `state` says so: their time for that is over once each has sent what it
/// sends before.
fn endThem(fx: *events.Fixture, numbers: []const u8, state: @TypeOf(States[0])) !void {
    if (!state.never_returns) return;
    for (numbers) |number| for (state.tells) |name| {
        if (!fx.site.awaitAsked(try Tab.browser(fx).format("{s}?{c}", .{ name, number }))) return error.ThePageHeardNothing;
    };
    page_ways.timeIsOver(fx.server);
}

/// The client has been told once of the end of `page`, at or after `from`, and the page, which was at `state`, of its own.
fn toldOf(page: Tab, from: usize, number: u8, state: @TypeOf(States[0])) !void {
    const browser: Tab = .browser(page.fx);
    // What came before is read.
    _ = try browser.ok("Browser.getVersion", .{});
    for ([_][]const u8{ "Target.detachedFromTarget", "Target.targetDestroyed" }) |event| {
        testing.expectEqual(1, page.fx.rec.countEvents(event, "", from, &.{.{ .path = "params.targetId", .equals = page.target }})) catch |err| {
            std.debug.print("{s} of page {c}\n", .{ event, number });
            return err;
        };
    }
    for (state.tells) |name| {
        if (!page.fx.site.awaitAsked(try page.format("{s}?{c}", .{ name, number }))) return error.ThePageHeardNothing;
    }
}

test "Browser.close tells every page of its end, and every client of each page's, before the program is asked to end" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try browserCloses(pages_in);
    }
}

fn browserCloses(pages_in: PagesIn) !void {
    for (States) |state| {
        errdefer std.debug.print("a page at: {s}\n", .{state.script});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = give_up.floor_ms };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        const first: Tab = .first(&fx);
        try first.go("/tells?1");
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const second = try first.opened("/tells?2", context);
        var other: tabs.Client = try .start(&fx, second.target);
        defer other.socket.close();
        try enter(first, state);
        try enter(second, state);
        const from = fx.rec.log.items.len;
        _ = try browser.ok("Browser.close", .{});
        // Told to end again, it goes on with that.
        _ = try browser.ok("Browser.close", .{});
        try endThem(&fx, "12", state);
        fx.server.waitUntilClosed();
        try toldOf(first, from, '1', state);
        try toldOf(second, from, '2', state);
        var gone = try other.socket.waitEvent("Target.detachedFromTarget");
        gone.deinit();
    }
}

test "Target.disposeBrowserContext tells the context's pages of their end, and is answered after it" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try contextGoes(pages_in);
    }
}

fn contextGoes(pages_in: PagesIn) !void {
    for (States) |state| {
        errdefer std.debug.print("a page at: {s}\n", .{state.script});
        // One for each page, and enough for what the browser keeps ready beside them.
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = give_up.floor_ms, .renderer_limit = 8 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const first = try Tab.first(&fx).opened("/tells?1", context);
        const second = try Tab.first(&fx).opened("/tells?2", context);
        try enter(first, state);
        try enter(second, state);
        const from = fx.rec.log.items.len;
        const disposing = try browser.tell("Target.disposeBrowserContext", .{ .browserContextId = context });
        // It is no context any more, for whoever asks.
        const listed = try browser.ok("Target.getBrowserContexts", .{});
        try testing.expectEqual(0, cdp.at(listed, "browserContextIds").?.array.items.len);
        try browser.refused("Target.disposeBrowserContext", .{ .browserContextId = context }, -32000, "Failed to find context with id");
        try endThem(&fx, "12", state);
        const answered = try browser.answerAt(disposing);
        try testing.expect(cdp.at(fx.rec.at(answered), "result") != null);
        for ([_]Tab{ first, second }) |page| {
            const gone = fx.rec.eventIndex("Target.targetDestroyed", "", from, &.{.{ .path = "params.targetId", .equals = page.target }}) orelse return error.NotTold;
            try testing.expect(gone < answered);
        }
        try toldOf(first, from, '1', state);
        try toldOf(second, from, '2', state);
    }
}

test "what a page sends as its context goes, or its tab, arrives where the network is slow" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try sentSlowly(pages_in);
    }
}

fn sentSlowly(pages_in: PagesIn) !void {
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = give_up.floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    for ([_][]const u8{ "Target.disposeBrowserContext", "Target.closeTarget" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        const context = if (std.mem.eql(u8, method, "Target.disposeBrowserContext")) cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").? else null;
        const page = try Tab.first(&fx).opened("/tells?2", context);
        // No request of the page leaves sooner than this, and its Browser is through with its end long before.
        _ = try page.ok("Network.enable", .{});
        _ = try page.ok("Network.emulateNetworkConditions", .{ .offline = false, .latency = 1000, .downloadThroughput = -1, .uploadThroughput = -1 });
        _ = if (context) |id| try browser.ok(method, .{ .browserContextId = id }) else try browser.ok(method, .{ .targetId = page.target });
        for (States[0].tells) |name| {
            if (!fx.site.awaitAsked(try page.format("{s}?2", .{name}))) return error.ThePageHeardNothing;
        }
        testing.allocator.free(try fx.site.takeAsked(testing.allocator));
    }
}

test "who asks for the script that keeps a page from its end stops none of the handlers of that end" {
    var fx: events.Fixture = .{ .close_wait_ms = give_up.floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    // The stop is asked for as the devtools thread asks for it, of the Browser itself. (Where a page has a process, that is not the test's to ask.)
    const host = try fx.browserHost();
    const browser: Tab = .browser(&fx);
    const page: Tab = .first(&fx);
    try page.go("/tells?1");
    // Another page of its site, on a thread of its own.
    const other = try page.opened("/goes.js", null);
    // The handler goes round until that one has set a cookie, which a script sees as it runs, once the stop was asked for: by a count of rounds it was
    // over before that on a fast machine, and went past the page's time on a busy one.
    try page.run("onpagehide = () => { navigator.sendBeacon('/begun'); while (!document.cookie.includes('over')); navigator.sendBeacon('/over') }");
    _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target });
    if (!fx.site.awaitAsked("/begun")) return error.ThePageHeardNothing;
    host.abortTabScript(fx.tab);
    try other.run("document.cookie = 'over=1'");
    if (!fx.site.awaitAsked("/pagehide?1")) return error.ThePageHeardNothing;
    if (!fx.site.awaitAsked("/over")) return error.TheHandlerWasStopped;
}

test "who disposes of a context on a session of its page's worker is answered when the page has gone, and not when the worker has" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        try workerDisposes(pages_in);
    }
}

fn workerDisposes(pages_in: PagesIn) !void {
    // (The page's handler never returns: it has the time in which its worker goes.)
    var fx: events.Fixture = .{ .own_processes = pages_in == .processes, .close_wait_ms = 100 };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
    const page = try browser.opened("/stays", context);
    const from = fx.rec.log.items.len;
    _ = try page.ok("Target.setAutoAttach", .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true });
    try page.expect("runs", "worker = new Worker('/goes.js'), new Promise(r => worker.onmessage = () => r('runs'))");
    const attached = fx.rec.at(try page.hears("Target.attachedToTarget", from, &.{}));
    const worker: Tab = .{ .fx = &fx, .session = cdp.stringAt(attached, "params.sessionId").? };
    _ = try worker.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
    try page.refused("Runtime.evaluate", .{ .expression = "1" }, -32001, "Session with given id not found.");
}

test "a page that a client closes has the whole of its pagehide, and one whose handler never returns closes all the same" {
    try closed(.with_handlers_that_return);
    try closed(.with_one_that_does_not);
}

fn closed(what: enum { with_handlers_that_return, with_one_that_does_not }) !void {
    var fx: events.Fixture = .{ .close_wait_ms = give_up.floor_ms };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    _ = try browser.ok("Target.setDiscoverTargets", .{ .discover = true });
    const first: Tab = .first(&fx);
    try first.go("/tells?1");
    switch (what) {
        .with_handlers_that_return => for (0..20) |_| {
            const page = try first.opened("/tells?2", null);
            const from = fx.rec.log.items.len;
            _ = try browser.ok("Target.closeTarget", .{ .targetId = page.target });
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
            try toldOf(page, from, '2', States[0]);
            testing.allocator.free(try fx.site.takeAsked(testing.allocator));
        },
        .with_one_that_does_not => for ([_][]const u8{ "Target.closeTarget", "Page.close" }) |method| {
            errdefer std.debug.print("{s}\n", .{method});
            const page = try first.beside("/tells?2");
            try enter(page, States[5]);
            testing.allocator.free(try fx.site.takeAsked(testing.allocator));
            page_ways.hasTime(fx.server);
            const from = fx.rec.log.items.len;
            _ = if (method[0] == 'T') try browser.ok(method, .{ .targetId = page.target }) else try page.ok(method, .{});
            try endThem(&fx, "2", States[5]);
            _ = try browser.hears("Target.targetDestroyed", from, &.{.{ .path = "params.targetId", .equals = page.target }});
            // They share a thread.
            try first.expect("tells", "document.title");
        },
    }
}
